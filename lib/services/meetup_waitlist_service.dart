import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'moderation_policy.dart';

/// 대기 신청과 모임 참여/취소를 한 곳에서 처리합니다.
/// 모든 정원 및 대기 순번 변경은 Firestore 트랜잭션으로 처리합니다.
class MeetupWaitlistResult {
  final String status;
  final int? position;
  final String? promotedUid;

  const MeetupWaitlistResult({
    required this.status,
    this.position,
    this.promotedUid,
  });
}

class MeetupWaitlistService {
  MeetupWaitlistService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  CollectionReference<Map<String, dynamic>> get _meetings =>
      _firestore.collection('meetings');
  CollectionReference<Map<String, dynamic>> get _users =>
      _firestore.collection('users');

  DateTime? _readDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  bool _isExpired(Map<String, dynamic> data) {
    if (data['status'] == 'closed' || data['isClosed'] == true) return true;
    final now = DateTime.now();
    final deadline = _readDate(data['deadline']);
    final expireAt = _readDate(data['expireAt']);
    return (deadline != null && !deadline.isAfter(now)) ||
        (expireAt != null && !expireAt.isAfter(now));
  }

  List<String> _readIds(dynamic value) {
    if (value is! Iterable) return <String>[];
    return value
        .map((item) => item?.toString().trim() ?? '')
        .where((item) => item.isNotEmpty)
        .toList();
  }

  /// 빈자리가 있고 대기자가 없으면 즉시 참여합니다.
  /// 정원이 찼거나 먼저 대기 중인 사람이 있으면 대기열 맨 뒤에 등록합니다.
  Future<MeetupWaitlistResult> joinOrWaitlist(String meetingId) async {
    final user = _auth.currentUser;
    if (user == null) throw StateError('로그인이 필요합니다.');
    if (meetingId.trim().isEmpty) throw ArgumentError('모임 ID가 비어 있습니다.');

    final uid = user.uid;
    final meetingRef = _meetings.doc(meetingId);
    final userRef = _users.doc(uid);

    return _firestore.runTransaction<MeetupWaitlistResult>((transaction) async {
      final meetingSnapshot = await transaction.get(meetingRef);
      if (!meetingSnapshot.exists) {
        return const MeetupWaitlistResult(status: 'missing');
      }

      final data = meetingSnapshot.data() ?? <String, dynamic>{};
      final creatorId = (data['creatorId'] ?? '').toString();
      final participants = _readIds(data['participants']);
      final waitlist = _readIds(data['waitlist']);

      if (creatorId == uid || participants.contains(uid)) {
        return const MeetupWaitlistResult(status: 'alreadyJoined');
      }

      // 신고 누적으로 이용 제한된 계정은 새 모임 참여 및 대기 신청을 할 수 없습니다.
      final userSnapshot = await transaction.get(userRef);
      if (!userSnapshot.exists) {
        return const MeetupWaitlistResult(status: 'profileMissing');
      }
      final userData = userSnapshot.data() ?? <String, dynamic>{};
      if (ModerationPolicy.isRestricted(userData)) {
        return const MeetupWaitlistResult(status: 'restricted');
      }

      final existingPosition = waitlist.indexOf(uid);
      if (existingPosition >= 0) {
        return MeetupWaitlistResult(
          status: 'alreadyWaitlisted',
          position: existingPosition + 1,
        );
      }

      if (_isExpired(data)) {
        return const MeetupWaitlistResult(status: 'expired');
      }

      final currentCount =
          (data['currentParticipants'] as num?)?.toInt() ?? participants.length;
      final maxCount = (data['maxParticipants'] as num?)?.toInt() ?? 4;

      // 먼저 대기 중인 사람이 있으면 새 신청자가 빈자리보다 앞서 참여하지 못하게 합니다.
      if (currentCount < maxCount && waitlist.isEmpty) {
        // 보안 규칙이 참여 횟수 증가와 모임 참여를 같은 트랜잭션인지 검증합니다.
        final oldMeetingCount =
            (userData['meetingCount'] as num?)?.toInt() ?? 0;

        transaction.update(meetingRef, {
          'participants': <String>[...participants, uid],
          'currentParticipants': currentCount + 1,
        });
        transaction.update(userRef, {
          'meetingCount': oldMeetingCount + 1,
          'lastJoinedMeetingId': meetingId,
        });

        return const MeetupWaitlistResult(status: 'joined');
      }

      final updatedWaitlist = <String>[...waitlist, uid];
      transaction.update(meetingRef, {'waitlist': updatedWaitlist});
      return MeetupWaitlistResult(
        status: 'waitlisted',
        position: updatedWaitlist.length,
      );
    });
  }

  /// 대기자 본인의 신청만 취소합니다. 다른 사람의 순서는 바뀌지 않습니다.
  Future<MeetupWaitlistResult> cancelWaitlist(String meetingId) async {
    final user = _auth.currentUser;
    if (user == null) throw StateError('로그인이 필요합니다.');

    final meetingRef = _meetings.doc(meetingId);
    return _firestore.runTransaction<MeetupWaitlistResult>((transaction) async {
      final snapshot = await transaction.get(meetingRef);
      if (!snapshot.exists) {
        return const MeetupWaitlistResult(status: 'missing');
      }

      final data = snapshot.data() ?? <String, dynamic>{};
      final waitlist = _readIds(data['waitlist']);
      final oldPosition = waitlist.indexOf(user.uid);
      if (oldPosition < 0) {
        return const MeetupWaitlistResult(status: 'notWaitlisted');
      }

      waitlist.removeAt(oldPosition);
      transaction.update(meetingRef, {'waitlist': waitlist});
      return MeetupWaitlistResult(
        status: 'waitlistCancelled',
        position: oldPosition + 1,
      );
    });
  }

  /// 제한되었거나 삭제된 계정이 대기열 맨 앞에 있으면 참여자가 먼저 정리합니다.
  /// 여러 명이 연속으로 제한된 경우에도 다음 정상 대기자가 나올 때까지 반복합니다.
  Future<void> _removeUnavailableWaitlistHeads({
    required String meetingId,
    required String callerUid,
  }) async {
    final meetingRef = _meetings.doc(meetingId);

    while (true) {
      final removed = await _firestore.runTransaction<bool>((transaction) async {
        final meetingSnapshot = await transaction.get(meetingRef);
        if (!meetingSnapshot.exists) return false;

        final data = meetingSnapshot.data() ?? <String, dynamic>{};
        final participants = _readIds(data['participants']);
        final creatorId = (data['creatorId'] ?? '').toString();
        if (creatorId != callerUid && !participants.contains(callerUid)) {
          return false;
        }

        final waitlist = _readIds(data['waitlist']);
        if (waitlist.isEmpty) return false;

        final firstUid = waitlist.first;
        final firstUserSnapshot = await transaction.get(_users.doc(firstUid));
        final firstUserData = firstUserSnapshot.data() ?? <String, dynamic>{};
        final unavailable = !firstUserSnapshot.exists ||
            ModerationPolicy.isRestricted(firstUserData);
        if (!unavailable) return false;

        transaction.update(meetingRef, {
          'waitlist': waitlist.skip(1).toList(),
        });
        return true;
      });

      if (!removed) break;
    }
  }

  /// 참여 취소 시 첫 번째 유효 대기자를 같은 트랜잭션에서 참여자로 승격합니다.
  /// 모임 마감 시간이 지난 경우에는 대기자를 승격하지 않습니다.
  Future<MeetupWaitlistResult> leaveMeeting(String meetingId) async {
    final user = _auth.currentUser;
    if (user == null) throw StateError('로그인이 필요합니다.');

    final uid = user.uid;
    final meetingRef = _meetings.doc(meetingId);

    await _removeUnavailableWaitlistHeads(
      meetingId: meetingId,
      callerUid: uid,
    );

    return _firestore.runTransaction<MeetupWaitlistResult>((transaction) async {
      final meetingSnapshot = await transaction.get(meetingRef);
      if (!meetingSnapshot.exists) {
        return const MeetupWaitlistResult(status: 'missing');
      }

      final data = meetingSnapshot.data() ?? <String, dynamic>{};
      final creatorId = (data['creatorId'] ?? '').toString();
      if (creatorId == uid) {
        return const MeetupWaitlistResult(status: 'creatorCannotLeave');
      }

      final participants = _readIds(data['participants']);
      final waitlist = _readIds(data['waitlist']);

      // 이미 참여자가 아니라면 대기 신청 취소인지 확인합니다.
      if (!participants.contains(uid)) {
        final position = waitlist.indexOf(uid);
        if (position < 0) {
          return const MeetupWaitlistResult(status: 'notParticipating');
        }
        waitlist.removeAt(position);
        transaction.update(meetingRef, {'waitlist': waitlist});
        return MeetupWaitlistResult(
          status: 'waitlistCancelled',
          position: position + 1,
        );
      }

      final currentCount =
          (data['currentParticipants'] as num?)?.toInt() ?? participants.length;
      final remainingParticipants =
          participants.where((participant) => participant != uid).toList();

      if (_isExpired(data) || waitlist.isEmpty) {
        transaction.update(meetingRef, {
          'participants': remainingParticipants,
          'currentParticipants': currentCount > 0 ? currentCount - 1 : 0,
        });
        return const MeetupWaitlistResult(status: 'left');
      }

      final promotedUid = waitlist.first;
      if (promotedUid == uid || participants.contains(promotedUid)) {
        return const MeetupWaitlistResult(status: 'invalidWaitlist');
      }

      // 참여 횟수 증가 역시 모임 참가자 변경과 동일한 트랜잭션에 기록합니다.
      final promotedUserRef = _users.doc(promotedUid);
      final promotedUserSnapshot = await transaction.get(promotedUserRef);
      if (!promotedUserSnapshot.exists) {
        return const MeetupWaitlistResult(status: 'promotedProfileMissing');
      }

      final promotedUserData =
          promotedUserSnapshot.data() ?? <String, dynamic>{};
      final oldMeetingCount =
          (promotedUserData['meetingCount'] as num?)?.toInt() ?? 0;
      final updatedParticipants = <String>[...remainingParticipants, promotedUid];
      final updatedWaitlist = waitlist.skip(1).toList();

      transaction.update(meetingRef, {
        'participants': updatedParticipants,
        // 한 명이 나가고 한 명이 승격되므로 참여 인원은 그대로 유지됩니다.
        'currentParticipants': currentCount,
        'waitlist': updatedWaitlist,
      });
      transaction.update(promotedUserRef, {
        'meetingCount': oldMeetingCount + 1,
        'lastPromotedMeetingId': meetingId,
      });

      return MeetupWaitlistResult(
        status: 'leftAndPromoted',
        promotedUid: promotedUid,
      );
    });
  }
}
