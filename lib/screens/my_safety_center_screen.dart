import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/user_block_service.dart';
import 'my_reports_screen.dart';

class MySafetyCenterScreen extends StatelessWidget {
  const MySafetyCenterScreen({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return const Scaffold(body: Center(child: Text('로그인이 필요합니다.')));
    }

    return DefaultTabController(
      length: 2,
      initialIndex: initialTab < 0 ? 0 : (initialTab > 1 ? 1 : initialTab),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('신고 · 차단 관리'),
          backgroundColor: Colors.green,
          foregroundColor: Colors.white,
          bottom: const TabBar(
            indicatorColor: Colors.white,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            tabs: [
              Tab(icon: Icon(Icons.block), text: '내 차단 목록'),
              Tab(icon: Icon(Icons.flag_outlined), text: '내 신고 내역'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _MyBlockedUsersTab(uid: user.uid),
            const MyReportsScreen(embedded: true),
          ],
        ),
      ),
    );
  }
}

class _MyBlockedUsersTab extends StatelessWidget {
  const _MyBlockedUsersTab({required this.uid});

  final String uid;

  Future<void> _unblock(BuildContext context, String targetUid, String name) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('차단 해제'),
        content: Text('$name님의 차단을 해제할까요?\n해제해도 과거 차단 기록은 중복 방지 목적으로 보관됩니다.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('취소')),
          ElevatedButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('해제하기')),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await UserBlockService().unblockUser(targetUid);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$name님의 차단을 해제했습니다.')),
        );
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('차단 해제에 실패했습니다: $error'), backgroundColor: Colors.red),
        );
      }
    }
  }

  DateTime? _date(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  String _dateText(DateTime? value) {
    if (value == null) return '시간 정보 없음';
    return '${value.year}.${value.month.toString().padLeft(2, '0')}.${value.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final service = UserBlockService();
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('users').doc(uid).snapshots(),
      builder: (context, userSnapshot) {
        if (userSnapshot.hasError) {
          return Center(child: Text('차단 목록을 불러오지 못했습니다.\n${userSnapshot.error}'));
        }
        if (!userSnapshot.hasData) {
          return const Center(child: CircularProgressIndicator(color: Colors.green));
        }
        final raw = userSnapshot.data?.data()?['blockedUsers'];
        final activeIds = raw is Iterable
            ? raw.map((value) => value.toString()).where((value) => value.isNotEmpty).toSet()
            : <String>{};

        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: service.myBlockEventsStream(uid),
          builder: (context, eventsSnapshot) {
            if (eventsSnapshot.hasError) {
              return Center(child: Text('차단 기록을 불러오지 못했습니다.\n${eventsSnapshot.error}'));
            }
            if (!eventsSnapshot.hasData) {
              return const Center(child: CircularProgressIndicator(color: Colors.green));
            }
            final events = eventsSnapshot.data!.docs.toList()
              ..sort((a, b) => (_date(b.data()['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0))
                  .compareTo(_date(a.data()['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0)));
            final eventTargetIds = events.map((e) => (e.data()['blockedId'] ?? '').toString()).toSet();
            final legacyIds = activeIds.where((id) => !eventTargetIds.contains(id)).toList();

            if (events.isEmpty && legacyIds.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.block, size: 52, color: Colors.grey),
                      SizedBox(height: 12),
                      Text('차단한 사용자가 없습니다.', style: TextStyle(fontWeight: FontWeight.bold)),
                      SizedBox(height: 6),
                      Text('채팅방 참여자 프로필에서 차단할 수 있습니다.', textAlign: TextAlign.center, style: TextStyle(color: Colors.black54)),
                    ],
                  ),
                ),
              );
            }

            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('내가 차단한 사용자', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 6),
                const Text('같은 사용자를 차단 해제 후 다시 차단해도 집계는 최초 1회만 반영됩니다. 차단 목록은 내 채팅 화면에만 적용됩니다.', style: TextStyle(color: Colors.black54, fontSize: 12, height: 1.4)),
                const SizedBox(height: 12),
                ...events.map((doc) {
                  final data = doc.data();
                  final targetId = (data['blockedId'] ?? '').toString();
                  final name = (data['blockedName'] ?? '이름 없음').toString();
                  final category = (data['category'] ?? '사유 미기재').toString();
                  final description = (data['description'] ?? '').toString();
                  final active = activeIds.contains(targetId);
                  return Card(
                    margin: const EdgeInsets.only(bottom: 9),
                    child: ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.person_off_outlined)),
                      title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: Text('$category · ${_dateText(_date(data['createdAt']))}${description.trim().isEmpty ? '' : '\n$description'}\n${active ? '현재 차단 중' : '차단 해제됨'}', maxLines: 4, overflow: TextOverflow.ellipsis),
                      isThreeLine: true,
                      trailing: active
                          ? TextButton(
                              onPressed: () => _unblock(context, targetId, name),
                              child: const Text('차단 해제'),
                            )
                          : const Text('해제됨', style: TextStyle(color: Colors.grey, fontSize: 12)),
                    ),
                  );
                }),
                ...legacyIds.map((targetId) => FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  future: FirebaseFirestore.instance.collection('users').doc(targetId).get(),
                  builder: (context, targetSnapshot) {
                    final name = (targetSnapshot.data?.data()?['displayName'] ?? '이름 없음').toString();
                    return Card(
                      child: ListTile(
                        leading: const CircleAvatar(child: Icon(Icons.person_off_outlined)),
                        title: Text(name),
                        subtitle: const Text('이전 버전에서 저장된 차단 목록'),
                        trailing: TextButton(
                          onPressed: () => _unblock(context, targetId, name),
                          child: const Text('차단 해제'),
                        ),
                      ),
                    );
                  },
                )),
              ],
            );
          },
        );
      },
    );
  }
}
