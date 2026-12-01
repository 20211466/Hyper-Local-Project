import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// 차단 결과. 차단 이력 문서는 사용자-대상 조합별로 한 번만 생성됩니다.
class BlockUserResult {
  final bool alreadyBlocked;
  final bool firstCountedBlock;

  const BlockUserResult({
    required this.alreadyBlocked,
    required this.firstCountedBlock,
  });
}

class UserBlockService {
  UserBlockService({FirebaseFirestore? firestore, FirebaseAuth? auth})
      : _firestore = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  static const List<String> allowedReasons = [
    '노쇼/무단 불참',
    '욕설 및 괴롭힘',
    '스팸 및 광고',
    '허위 모임 정보',
    '사기 및 금전 요구',
    '위협 및 안전 문제',
    '기타 부적절한 행동',
  ];

  String? get _uid => _auth.currentUser?.uid;

  Stream<List<String>> watchBlockedUsers(String uid) {
    return _firestore.collection('users').doc(uid).snapshots().map((snapshot) {
      final raw = snapshot.data()?['blockedUsers'];
      if (raw is! Iterable) return <String>[];
      return raw.map((value) => value.toString())
          .where((value) => value.isNotEmpty).toSet().toList();
    });
  }

  /// 현재 사용자가 남긴 차단 이력만 조회합니다. 대상자는 누가 차단했는지 볼 수 없습니다.
  Stream<QuerySnapshot<Map<String, dynamic>>> myBlockEventsStream(String uid) {
    return _firestore.collection('block_events').doc(uid)
        .collection('targets')
        .snapshots();
  }

  /// 현재 로그인한 사용자가 같은 대상에 남기는 차단 집계 기록은 평생 1회만 생성합니다.
  /// 차단 해제 후 다시 차단해도 메시지 숨김은 재적용되지만 누적 횟수는 증가하지 않습니다.
  Future<BlockUserResult> blockUser({
    required String targetUid,
    required String meetingId,
    required String category,
    required String description,
  }) async {
    final uid = _uid;
    if (uid == null) throw StateError('로그인이 필요합니다.');
    if (targetUid.trim().isEmpty || meetingId.trim().isEmpty) {
      throw ArgumentError('차단할 사용자 또는 모임 정보가 없습니다.');
    }
    if (targetUid == uid) throw StateError('본인은 차단할 수 없습니다.');
    if (targetUid == 'ai_fairy') throw StateError('AI 요정은 차단할 수 없습니다.');
    if (!allowedReasons.contains(category)) {
      throw ArgumentError('지원하지 않는 차단 사유입니다.');
    }
    if (description.trim().length > 500) {
      throw ArgumentError('상세 사유는 500자 이내로 입력해 주세요.');
    }

    final currentUser = _auth.currentUser!;
    final myRef = _firestore.collection('users').doc(uid);
    final targetRef = _firestore.collection('users').doc(targetUid);
    final meetingRef = _firestore.collection('meetings').doc(meetingId);
    final eventRef = _firestore.collection('block_events').doc(uid)
        .collection('targets').doc(targetUid);

    return _firestore.runTransaction<BlockUserResult>((transaction) async {
      final mySnapshot = await transaction.get(myRef);
      final targetSnapshot = await transaction.get(targetRef);
      final meetingSnapshot = await transaction.get(meetingRef);
      final eventSnapshot = await transaction.get(eventRef);

      if (!mySnapshot.exists) throw StateError('내 사용자 프로필을 찾을 수 없습니다.');
      if (!targetSnapshot.exists) throw StateError('차단할 사용자의 프로필을 찾을 수 없습니다.');
      if (!meetingSnapshot.exists) throw StateError('모임 정보를 찾을 수 없습니다.');

      final meetingData = meetingSnapshot.data() ?? <String, dynamic>{};
      final participants = meetingData['participants'];
      final members = <String>{
        if (participants is Iterable) ...participants.map((value) => value.toString()),
        if ((meetingData['creatorId'] ?? '').toString().isNotEmpty)
          meetingData['creatorId'].toString(),
      };
      if (!members.contains(uid) || !members.contains(targetUid)) {
        throw StateError('같은 모임 참여자 사이에서만 차단할 수 있습니다.');
      }

      final userData = mySnapshot.data() ?? <String, dynamic>{};
      final rawBlocked = userData['blockedUsers'];
      if (rawBlocked != null && rawBlocked is! List) {
        throw StateError('차단 목록 데이터 형식이 올바르지 않습니다.');
      }
      final blockedUsers = rawBlocked is List
          ? rawBlocked.map((value) => value.toString()).toList()
          : <String>[];
      if (blockedUsers.contains(targetUid)) {
        return const BlockUserResult(alreadyBlocked: true, firstCountedBlock: false);
      }

      blockedUsers.add(targetUid);
      transaction.update(myRef, {'blockedUsers': blockedUsers});

      final createsFirstEvent = !eventSnapshot.exists;
      if (createsFirstEvent) {
        final myName = (userData['displayName'] ?? currentUser.displayName ?? '익명').toString();
        final targetData = targetSnapshot.data() ?? <String, dynamic>{};
        final targetName = (targetData['displayName'] ?? '이름 없음').toString();
        transaction.set(eventRef, {
          'blockerId': uid,
          'blockerName': myName,
          'blockedId': targetUid,
          'blockedName': targetName,
          'meetingId': meetingId,
          'meetingTitle': (meetingData['title'] ?? '제목 없음').toString(),
          'category': category,
          'description': description.trim(),
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      return BlockUserResult(
        alreadyBlocked: false,
        firstCountedBlock: createsFirstEvent,
      );
    });
  }

  /// 차단 해제는 현재 사용자 본인의 메시지 필터만 변경합니다.
  /// 차단 집계 기록은 남겨 같은 대상을 재차단해도 중복 집계되지 않습니다.
  Future<void> unblockUser(String targetUid) async {
    final uid = _uid;
    if (uid == null) throw StateError('로그인이 필요합니다.');
    if (targetUid.trim().isEmpty) return;

    final userRef = _firestore.collection('users').doc(uid);
    await _firestore.runTransaction((transaction) async {
      final snapshot = await transaction.get(userRef);
      if (!snapshot.exists) throw StateError('내 사용자 프로필을 찾을 수 없습니다.');
      final raw = snapshot.data()?['blockedUsers'];
      if (raw == null) return;
      if (raw is! List) throw StateError('차단 목록 데이터 형식이 올바르지 않습니다.');
      final blockedUsers = raw.map((value) => value.toString()).toList();
      if (!blockedUsers.contains(targetUid)) return;
      blockedUsers.removeWhere((value) => value == targetUid);
      transaction.update(userRef, {'blockedUsers': blockedUsers});
    });
  }
}
