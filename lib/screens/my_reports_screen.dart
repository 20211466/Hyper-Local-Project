import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/report_service.dart';

/// 현재 로그인한 사용자가 직접 제출한 신고만 확인하는 화면입니다.
/// 신고 대상자나 다른 사용자의 신고 내역은 표시하지 않습니다.
class MyReportsScreen extends StatelessWidget {
  const MyReportsScreen({super.key, this.embedded = false});

  final bool embedded;

  DateTime? _readDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  String _formatDate(DateTime? value) {
    if (value == null) return '시간 정보 없음';
    return '${value.year}.${value.month.toString().padLeft(2, '0')}.${value.day.toString().padLeft(2, '0')} '
        '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'confirmed':
        return '신고 인정';
      case 'dismissed':
        return '신고 기각';
      default:
        return '검토 중';
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'confirmed':
        return Colors.green;
      case 'dismissed':
        return Colors.grey;
      default:
        return Colors.orange;
    }
  }

  void _showReportDetail(
    BuildContext context,
    Map<String, dynamic> data,
  ) {
    final status = (data['status'] ?? 'pending').toString();
    final createdAt = _readDate(data['createdAt']);
    final reviewedAt = _readDate(data['reviewedAt']);
    final targetName = (data['reportedName'] ?? '사용자 정보 없음').toString();
    final meetingTitle = (data['meetingTitle'] ?? '모임 정보 없음').toString();
    final category = (data['category'] ?? '기타').toString();
    final description = (data['description'] ?? '').toString().trim();
    final adminNote = (data['adminNote'] ?? '').toString().trim();

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            const Expanded(child: Text('신고 상세 내역')),
            _StatusBadge(
              label: _statusLabel(status),
              color: _statusColor(status),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _DetailLine(label: '신고 대상', value: targetName),
              _DetailLine(label: '모임', value: meetingTitle),
              _DetailLine(label: '신고 유형', value: category),
              _DetailLine(label: '신고 일시', value: _formatDate(createdAt)),
              if (description.isNotEmpty)
                _DetailLine(label: '신고 내용', value: description),
              if (status != 'pending') ...[
                const Divider(height: 24),
                _DetailLine(
                  label: '처리 일시',
                  value: _formatDate(reviewedAt),
                ),
                _DetailLine(
                  label: '관리자 처리 결과',
                  value: adminNote.isNotEmpty
                      ? adminNote
                      : '관리자 검토가 완료되었습니다.',
                ),
              ] else ...[
                const Divider(height: 24),
                const Text(
                  '신고가 접수되어 관리자 검토를 기다리고 있습니다. 신고 접수만으로 상대방에게 제재가 적용되지는 않습니다.',
                  style: TextStyle(color: Colors.black54, height: 1.4),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('닫기'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('내 신고 내역')),
        body: const Center(child: Text('로그인 후 확인할 수 있습니다.')),
      );
    }

    return Scaffold(
      appBar: embedded
          ? null
          : AppBar(
              title: const Text('내 신고 내역'),
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
            ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: ReportService().myReportsStream(user.uid),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline, color: Colors.red, size: 42),
                    const SizedBox(height: 12),
                    const Text(
                      '신고 내역을 불러오지 못했습니다.',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${snapshot.error}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  ],
                ),
              ),
            );
          }

          if (!snapshot.hasData) {
            return const Center(
              child: CircularProgressIndicator(color: Colors.green),
            );
          }

          final reports = snapshot.data!.docs.toList();
          reports.sort((a, b) {
            final aDate = _readDate(a.data()['createdAt']) ??
                DateTime.fromMillisecondsSinceEpoch(0);
            final bDate = _readDate(b.data()['createdAt']) ??
                DateTime.fromMillisecondsSinceEpoch(0);
            return bDate.compareTo(aDate);
          });

          if (reports.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.flag_outlined,
                      size: 54,
                      color: Colors.grey.shade400,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '아직 신고한 내역이 없습니다.',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '모임에서 부적절한 행동을 발견하면 신고할 수 있으며, 접수한 신고의 처리 상태가 여기에 표시됩니다.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.black54, height: 1.45),
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: reports.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final data = reports[index].data();
              final status = (data['status'] ?? 'pending').toString();
              final targetName =
                  (data['reportedName'] ?? '사용자 정보 없음').toString();
              final meetingTitle =
                  (data['meetingTitle'] ?? '모임 정보 없음').toString();
              final category = (data['category'] ?? '기타').toString();
              final createdAt = _readDate(data['createdAt']);
              final color = _statusColor(status);

              return Card(
                elevation: 1,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: Colors.grey.shade200),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _showReportDetail(context, data),
                  child: Padding(
                    padding: const EdgeInsets.all(15),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                category,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            _StatusBadge(
                              label: _statusLabel(status),
                              color: color,
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        Text(
                          '신고 대상: $targetName',
                          style: const TextStyle(fontSize: 13),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '모임: $meetingTitle',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.black54,
                          ),
                        ),
                        const SizedBox(height: 9),
                        Row(
                          children: [
                            const Icon(
                              Icons.schedule,
                              size: 14,
                              color: Colors.grey,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              _formatDate(createdAt),
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.black54,
                              ),
                            ),
                            const Spacer(),
                            const Text(
                              '상세 보기',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.green,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(width: 3),
                            const Icon(
                              Icons.chevron_right,
                              size: 17,
                              color: Colors.green,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _DetailLine extends StatelessWidget {
  const _DetailLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: Colors.black54,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          SelectableText(value, style: const TextStyle(height: 1.4)),
        ],
      ),
    );
  }
}
