import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'moderation_policy.dart';

/// 신고 접수를 처리합니다. 신고 접수만으로 제재하지 않고,
/// 관리자가 사건을 인정했을 때만 누적 위반 횟수와 단계별 제재가 적용됩니다.
class ReportService {
  ReportService({FirebaseFirestore? firestore, FirebaseAuth? auth})
    : _firestore = firestore ?? FirebaseFirestore.instance,
      _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  static const List<String> allowedCategories = [
    '노쇼/무단 불참',
    '욕설 및 괴롭힘',
    '스팸 및 광고',
    '허위 모임 정보',
    '사기 및 금전 요구',
    '위협 및 안전 문제',
    '기타 부적절한 행동',
  ];

  Future<bool> isUserRestricted(String uid) async {
    final snapshot = await _firestore.collection('users').doc(uid).get();
    return ModerationPolicy.isRestricted(snapshot.data());
  }

  /// 로그인한 사용자가 직접 제출한 신고 내역만 실시간으로 조회합니다.
  /// 정렬은 화면에서 수행하여 별도의 복합 인덱스 의존성을 줄입니다.
  Stream<QuerySnapshot<Map<String, dynamic>>> myReportsStream(String uid) {
    return _firestore
        .collection('reports')
        .where('reporterId', isEqualTo: uid)
        .snapshots();
  }

  /// result: submitted, alreadyReported, notMeetingMember, profileMissing,
  /// meetingMissing, selfReport
  Future<String> submitReport({
    required String meetingId,
    required String reportedId,
    required String category,
    required String description,
  }) async {
    final reporter = _auth.currentUser;
    if (reporter == null) throw StateError('로그인이 필요합니다.');
    if (reportedId == reporter.uid) return 'selfReport';
    if (!allowedCategories.contains(category)) {
      throw ArgumentError.value(category, 'category', '지원하지 않는 신고 유형입니다.');
    }
    if (description.trim().length > 500) {
      throw ArgumentError('신고 상세 내용은 500자 이내로 입력해 주세요.');
    }
    if (meetingId.trim().isEmpty || reportedId.trim().isEmpty) {
      throw ArgumentError('모임 또는 신고 대상 정보가 없습니다.');
    }

    // 한 신고자는 같은 모임에서 같은 계정을 한 번만 신고할 수 있습니다.
    // 다른 모임에서 발생한 별도 사건은 새 신고로 접수할 수 있습니다.
    final reportId = '${reporter.uid}_${reportedId}_$meetingId';
    final caseId = '${meetingId}_$reportedId';
    final reportRef = _firestore.collection('reports').doc(reportId);
    final meetingRef = _firestore.collection('meetings').doc(meetingId);
    final reporterRef = _firestore.collection('users').doc(reporter.uid);
    final targetRef = _firestore.collection('users').doc(reportedId);

    return _firestore.runTransaction<String>((transaction) async {
      final reportSnapshot = await transaction.get(reportRef);
      final meetingSnapshot = await transaction.get(meetingRef);
      final reporterSnapshot = await transaction.get(reporterRef);
      final targetSnapshot = await transaction.get(targetRef);

      if (reportSnapshot.exists) return 'alreadyReported';
      if (!meetingSnapshot.exists) return 'meetingMissing';
      if (!reporterSnapshot.exists || !targetSnapshot.exists) {
        return 'profileMissing';
      }

      final meetingData = meetingSnapshot.data() ?? <String, dynamic>{};
      final members = <String>{
        ...((meetingData['participants'] is Iterable)
            ? (meetingData['participants'] as Iterable).map((e) => e.toString())
            : <String>[]),
        if ((meetingData['creatorId'] ?? '').toString().isNotEmpty)
          meetingData['creatorId'].toString(),
      };
      if (!members.contains(reporter.uid) || !members.contains(reportedId)) {
        return 'notMeetingMember';
      }

      final reporterData = reporterSnapshot.data() ?? <String, dynamic>{};
      final targetData = targetSnapshot.data() ?? <String, dynamic>{};
      final reporterName = (reporterData['displayName'] ??
              reporter.displayName ??
              '익명')
          .toString();
      final targetName = (targetData['displayName'] ?? '이름 없음').toString();
      final meetingTitle = (meetingData['title'] ?? '제목 없음').toString();

      transaction.set(reportRef, {
        'reporterId': reporter.uid,
        'reporterName': reporterName,
        'reportedId': reportedId,
        'reportedName': targetName,
        'meetingId': meetingId,
        'meetingTitle': meetingTitle,
        'caseId': caseId,
        'category': category,
        'description': description.trim(),
        'status': 'pending',
        'createdAt': FieldValue.serverTimestamp(),
      });

      // 신고 접수 단계에서는 reportCount, 제재 횟수, 계정 상태를 변경하지 않습니다.
      return 'submitted';
    });
  }
}
