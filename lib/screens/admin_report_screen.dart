import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/moderation_policy.dart';

class AdminReportScreen extends StatelessWidget {
  const AdminReportScreen({super.key});

  DateTime? _readDate(dynamic value) => ModerationPolicy.readDate(value);

  String _formatDate(DateTime value) {
    return '${value.year}.${value.month.toString().padLeft(2, '0')}.${value.day.toString().padLeft(2, '0')} '
        '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _resolveCase({
    required BuildContext context,
    required String caseId,
    required String reportedId,
    required String meetingId,
    required String meetingTitle,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> pendingReports,
    required bool uphold,
  }) async {
    final admin = FirebaseAuth.instance.currentUser;
    if (admin == null || pendingReports.isEmpty) return;

    final firestore = FirebaseFirestore.instance;
    final userRef = firestore.collection('users').doc(reportedId);
    final caseRef = firestore.collection('moderation_cases').doc(caseId);
    final reportRefs = pendingReports.map((report) => report.reference).toList();

    try {
      final result = await firestore.runTransaction<String>((transaction) async {
        // 모든 문서를 먼저 읽고 그 다음에 쓰기를 시작합니다.
        final userSnapshot = await transaction.get(userRef);
        final caseSnapshot = await transaction.get(caseRef);
        final reportSnapshots = <DocumentSnapshot<Map<String, dynamic>>>[];
        for (final ref in reportRefs) {
          reportSnapshots.add(await transaction.get(ref));
        }

        if (!userSnapshot.exists) return 'profileMissing';
        final pending = reportSnapshots
            .where((snapshot) =>
                snapshot.exists && snapshot.data()?['status'] == 'pending')
            .toList();
        if (pending.isEmpty) return 'noPending';

        final existingCase = caseSnapshot.data() ?? <String, dynamic>{};
        final alreadyCounted = existingCase['counted'] == true;
        if (!uphold && alreadyCounted) return 'alreadyConfirmed';

        final userData = userSnapshot.data() ?? <String, dynamic>{};
        var violationNumber =
            (userData['confirmedViolationCount'] as num?)?.toInt() ?? 0;
        final uniqueBlockCount =
            (userData['uniqueBlockCount'] as num?)?.toInt() ?? 0;
        var effectiveStrikeCount = ModerationPolicy.effectiveStrikeCount(
          confirmedViolationCount: violationNumber,
          uniqueBlockCount: uniqueBlockCount,
        );
        String sanctionLabel = (existingCase['sanctionLabel'] ?? '').toString();
        DateTime? restrictionUntil = ModerationPolicy.readDate(
          userData['restrictionUntil'],
        );
        // 기존 버전에서 이미 영구 제한된 계정은 관리자 수동 해제 전까지 유지합니다.
        final permanent = userData['permanentRestriction'] == true;

        if (uphold && !alreadyCounted) {
          violationNumber += 1;
          effectiveStrikeCount = ModerationPolicy.effectiveStrikeCount(
            confirmedViolationCount: violationNumber,
            uniqueBlockCount: uniqueBlockCount,
          );
          final sanction = ModerationPolicy.sanctionFor(effectiveStrikeCount);
          sanctionLabel = sanction.label;
          final now = DateTime.now();

          // 경고 단계는 기존에 진행 중인 제한을 해제하지 않습니다.
          if (!permanent && sanction.restrictionDays != null) {
            restrictionUntil = ModerationPolicy.addRestrictionDays(
              now: now,
              currentUntil: restrictionUntil,
              days: sanction.restrictionDays!,
            );
          }

          final userUpdate = <String, dynamic>{
            'confirmedViolationCount': violationNumber,
            'restrictionLevel': effectiveStrikeCount,
            'permanentRestriction': permanent,
            'accountStatus': (permanent ||
                    (restrictionUntil != null && restrictionUntil.isAfter(now)))
                ? 'restricted'
                : 'active',
            'restrictionReason': sanction.message,
            'lastSanctionAt': FieldValue.serverTimestamp(),
            'lastSanctionBy': admin.uid,
            'lastSanctionMeetingId': meetingId,
            'adminReviewedBy': admin.uid,
            'adminReviewedAt': FieldValue.serverTimestamp(),
            'needsAdminReview': false,
          };
          if (!permanent && restrictionUntil != null && restrictionUntil.isAfter(now)) {
            userUpdate['restrictionUntil'] = Timestamp.fromDate(restrictionUntil);
          } else if (!permanent) {
            userUpdate['restrictionUntil'] = FieldValue.delete();
          }
          transaction.update(userRef, userUpdate);
        } else if (uphold && alreadyCounted) {
          violationNumber = (existingCase['violationNumber'] as num?)?.toInt() ?? violationNumber;
          effectiveStrikeCount = (existingCase['effectiveStrikeCount'] as num?)?.toInt() ?? effectiveStrikeCount;
          sanctionLabel = (existingCase['sanctionLabel'] ?? sanctionLabel).toString();
        }

        final decision = uphold ? 'confirmed' : 'dismissed';
        final adminNote = uphold
            ? (alreadyCounted
                ? '기존에 인정된 동일 모임 사건의 추가 신고로 확인했습니다. 제재 횟수는 추가되지 않았습니다.'
                : '관리자 검토 결과 위반이 인정되어 $sanctionLabel 제재를 적용했습니다.')
            : '관리자 검토 결과 신고 내용을 확인할 근거가 부족하여 기각했습니다.';

        for (final reportSnapshot in pending) {
          transaction.update(reportSnapshot.reference, {
            'status': decision,
            'reviewedBy': admin.uid,
            'reviewedAt': FieldValue.serverTimestamp(),
            'adminNote': adminNote,
          });
        }

        transaction.set(
          caseRef,
          {
            'caseId': caseId,
            'reportedId': reportedId,
            'meetingId': meetingId,
            'meetingTitle': meetingTitle,
            'status': decision,
            'counted': uphold || alreadyCounted,
            'violationNumber': violationNumber,
            'effectiveStrikeCount': effectiveStrikeCount,
            'sanctionLabel': sanctionLabel,
            'reviewedBy': admin.uid,
            'reviewedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        return uphold
            ? (alreadyCounted ? 'confirmedNoExtraStrike' : 'confirmed')
            : 'dismissed';
      });

      if (!context.mounted) return;
      final message = switch (result) {
        'confirmed' => '신고를 인정했습니다. $caseId 사건이 제재 횟수에 반영되었습니다.',
        'confirmedNoExtraStrike' => '추가 신고를 기존 사건에 연결했습니다. 중복 제재는 적용하지 않았습니다.',
        'dismissed' => '신고를 기각했습니다. 제재 횟수에는 반영되지 않았습니다.',
        'alreadyConfirmed' => '이미 인정된 사건은 기각으로 되돌릴 수 없습니다.',
        'noPending' => '검토할 대기 신고가 없습니다. 목록을 새로고침해 주세요.',
        'profileMissing' => '신고 대상자의 프로필을 찾을 수 없습니다.',
        _ => '신고 검토를 처리했습니다.',
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: result == 'dismissed' ? Colors.green : Colors.blueGrey,
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('신고 검토 처리에 실패했습니다: $error'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return const Scaffold(body: Center(child: Text('로그인이 필요합니다.')));
    }
    final firestore = FirebaseFirestore.instance;

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: firestore.collection('admins').doc(user.uid).snapshots(),
      builder: (context, adminSnapshot) {
        final adminData = adminSnapshot.data?.data();
        if (adminSnapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (!adminSnapshot.hasData ||
            !adminSnapshot.data!.exists ||
            adminData?['enabled'] != true) {
          return Scaffold(
            appBar: AppBar(title: const Text('신고 관리')),
            body: const Center(child: Text('관리자 권한이 없습니다.')),
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: const Text('신고 관리'),
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
          ),
          body: Column(
            children: [
              _buildPolicyGuide(),
              Expanded(
                child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: firestore
                      .collection('reports')
                      .orderBy('createdAt', descending: true)
                      .snapshots(),
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            '신고 목록을 불러오지 못했습니다.\n${snapshot.error}',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }

                    final grouped = <String,
                        List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
                    for (final report in snapshot.data!.docs) {
                      final data = report.data();
                      final targetId = (data['reportedId'] ?? '').toString();
                      final meetingId = (data['meetingId'] ?? '').toString();
                      if (targetId.isEmpty || meetingId.isEmpty) continue;
                      final caseId = (data['caseId'] ?? '${meetingId}_$targetId')
                          .toString();
                      grouped.putIfAbsent(caseId, () => []).add(report);
                    }

                    if (grouped.isEmpty) {
                      return const Center(child: Text('접수된 신고가 없습니다.'));
                    }

                    final entries = grouped.entries.toList()
                      ..sort((a, b) {
                        final aDate = _readDate(a.value.first.data()['createdAt']) ??
                            DateTime.fromMillisecondsSinceEpoch(0);
                        final bDate = _readDate(b.value.first.data()['createdAt']) ??
                            DateTime.fromMillisecondsSinceEpoch(0);
                        return bDate.compareTo(aDate);
                      });

                    return ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        final reports = entry.value;
                        final first = reports.first.data();
                        final targetId = (first['reportedId'] ?? '').toString();
                        final meetingId = (first['meetingId'] ?? '').toString();
                        final meetingTitle =
                            (first['meetingTitle'] ?? '제목 없음').toString();
                        final pending = reports
                            .where((report) => report.data()['status'] == 'pending')
                            .toList();

                        return _buildCaseCard(
                          context: context,
                          caseId: entry.key,
                          targetId: targetId,
                          meetingId: meetingId,
                          meetingTitle: meetingTitle,
                          reports: reports,
                          pending: pending,
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPolicyGuide() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.blueGrey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.blueGrey.shade100),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('단계별 제재 기준', style: TextStyle(fontWeight: FontWeight.bold)),
          SizedBox(height: 6),
          Text('1단계: 경고  ·  2단계: 3일  ·  3단계: 7일  ·  4단계: 14일  ·  5단계 이상: 30일 제한',
              style: TextStyle(fontSize: 12, height: 1.4)),
          SizedBox(height: 3),
          Text('서로 다른 사용자 3명의 차단을 제재 단계 1회로 환산하고, 관리자 확정 신고 사건은 1회씩 더합니다. 동일 모임의 동일 사건 신고는 중복 누적하지 않습니다.',
              style: TextStyle(fontSize: 11, color: Colors.black54, height: 1.35)),
        ],
      ),
    );
  }

  Widget _buildCaseCard({
    required BuildContext context,
    required String caseId,
    required String targetId,
    required String meetingId,
    required String meetingTitle,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> reports,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> pending,
  }) {
    final first = reports.first.data();
    final targetName = (first['reportedName'] ?? '이름 없음').toString();

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('moderation_cases')
          .doc(caseId)
          .snapshots(),
      builder: (context, caseSnapshot) {
        final caseData = caseSnapshot.data?.data() ?? <String, dynamic>{};
        final alreadyCounted = caseData['counted'] == true;

        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.flag, color: Colors.redAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        targetName,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    Text(
                      '신고 ${reports.length}건',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.redAccent,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text('대상 UID: $targetId',
                    style: const TextStyle(fontSize: 10, color: Colors.black45)),
                Text('모임: $meetingTitle',
                    style: const TextStyle(fontSize: 12, color: Colors.black54)),
                Text('검토 대기 ${pending.length}건',
                    style: const TextStyle(fontSize: 12, color: Colors.black54)),
                StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  stream: FirebaseFirestore.instance
                      .collection('users')
                      .doc(targetId)
                      .snapshots(),
                  builder: (context, userSnapshot) {
                    final userData = userSnapshot.data?.data() ??
                        <String, dynamic>{};
                    final count = (userData['confirmedViolationCount'] as num?)?.toInt() ?? 0;
                    final uniqueBlocks = (userData['uniqueBlockCount'] as num?)?.toInt() ?? 0;
                    final effectiveCount = ModerationPolicy.effectiveStrikeCount(
                      confirmedViolationCount: count,
                      uniqueBlockCount: uniqueBlocks,
                    );
                    final restricted = ModerationPolicy.isRestricted(userData);
                    final permanent = userData['permanentRestriction'] == true;
                    final until = ModerationPolicy.restrictionUntil(userData);
                    String statusText;
                    if (permanent) {
                      statusText = '현재 영구 이용 제한';
                    } else if (restricted && until != null) {
                      statusText = '현재 이용 제한 · ${_formatDate(until)}까지';
                    } else {
                      statusText = restricted ? '현재 이용 제한 중' : '현재 이용 가능';
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Text(
                        '확정 신고 $count회 · 서로 다른 차단자 $uniqueBlocks명 · 누적 제재 단계 $effectiveCount · $statusText',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: restricted ? Colors.red.shade700 : Colors.blueGrey,
                        ),
                      ),
                    );
                  },
                ),
                const Divider(height: 20),
                ...reports.map((report) {
                  final data = report.data();
                  final status = (data['status'] ?? 'pending').toString();
                  final createdAt = _readDate(data['createdAt']);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                (data['category'] ?? '기타').toString(),
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                            _statusChip(status),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '신고자: ${(data['reporterName'] ?? '익명').toString()} (${(data['reporterId'] ?? '').toString()})',
                          style: const TextStyle(fontSize: 11, color: Colors.black54),
                        ),
                        if ((data['description'] ?? '').toString().trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 5),
                            child: Text(
                              data['description'].toString(),
                              style: const TextStyle(fontSize: 13, height: 1.35),
                            ),
                          ),
                        if (createdAt != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              _formatDate(createdAt),
                              style: const TextStyle(fontSize: 10, color: Colors.black45),
                            ),
                          ),
                        if (status != 'pending' &&
                            (data['adminNote'] ?? '').toString().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '관리자 메모: ${data['adminNote']}',
                              style: const TextStyle(fontSize: 11, color: Colors.black54),
                            ),
                          ),
                      ],
                    ),
                  );
                }),
                if (pending.isNotEmpty) ...[
                  const Divider(height: 12),
                  if (alreadyCounted)
                    const Text(
                      '이 모임 사건은 이미 제재 횟수에 반영되었습니다. 추가 신고는 동일 사건의 참고 자료로만 기록됩니다.',
                      style: TextStyle(fontSize: 11, color: Colors.black54),
                    )
                  else
                    const Text(
                      '신고를 인정하면 이 모임 사건을 위반 1회로 계산합니다. 같은 사건의 신고자가 여러 명이어도 제재 횟수는 1회만 증가합니다.',
                      style: TextStyle(fontSize: 11, color: Colors.black54),
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      if (!alreadyCounted) ...[
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _resolveCase(
                              context: context,
                              caseId: caseId,
                              reportedId: targetId,
                              meetingId: meetingId,
                              meetingTitle: meetingTitle,
                              pendingReports: pending,
                              uphold: false,
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.green,
                            ),
                            child: const Text('신고 기각'),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: ElevatedButton(
                          onPressed: () => _resolveCase(
                            context: context,
                            caseId: caseId,
                            reportedId: targetId,
                            meetingId: meetingId,
                            meetingTitle: meetingTitle,
                            pendingReports: pending,
                            uphold: true,
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.redAccent,
                            foregroundColor: Colors.white,
                          ),
                          child: Text(alreadyCounted ? '추가 신고 확인' : '신고 인정 · 제재 적용'),
                        ),
                      ),
                    ],
                  ),
                ] else if (caseData['status'] == 'confirmed') ...[
                  const Divider(height: 12),
                  Text(
                    '제재 반영: ${caseData['sanctionLabel'] ?? '확정 처리'}',
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ] else if (caseData['status'] == 'dismissed')
                  const Text(
                    '관리자 검토 결과 기각된 사건입니다. 이후 새로운 신고가 접수되면 다시 검토할 수 있습니다.',
                    style: TextStyle(fontSize: 11, color: Colors.black54),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _statusChip(String status) {
    final isPending = status == 'pending';
    final isConfirmed = status == 'confirmed';
    final text = isPending ? '검토 대기' : (isConfirmed ? '인정' : '기각');
    final color = isPending
        ? Colors.orange
        : (isConfirmed ? Colors.red : Colors.green);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
