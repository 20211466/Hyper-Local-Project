import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/chat_service.dart';
import '../widgets/meetup_card.dart';

const List<String> _hostCategories = ['운동', '식사', '공부', '게임', '산책', '기타'];

DateTime? _readDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

/// 모집이 끝난 모임인지 판단합니다. (조기 마감, 마감 시각 경과, 만료)
bool _isMeetingEnded(Map<String, dynamic> data) {
  if (data['status'] == 'closed' || data['isClosed'] == true) return true;
  final now = DateTime.now();
  final deadline = _readDate(data['deadline']);
  if (deadline != null && !deadline.isAfter(now)) return true;
  final expireAt = _readDate(data['expireAt']);
  return expireAt != null && !expireAt.isAfter(now);
}

/// 방장을 제외한 참여자 UID 목록.
List<String> _guestIds(Map<String, dynamic> data) {
  final creatorId = (data['creatorId'] ?? '').toString();
  final raw = data['participants'];
  if (raw is! Iterable) return <String>[];
  return raw
      .map((value) => value.toString().trim())
      .where((id) => id.isNotEmpty && id != creatorId)
      .toSet()
      .toList();
}

String _formatDateTime(DateTime value) {
  final mm = value.month.toString().padLeft(2, '0');
  final dd = value.day.toString().padLeft(2, '0');
  final hh = value.hour.toString().padLeft(2, '0');
  final mi = value.minute.toString().padLeft(2, '0');
  return '${value.year}.$mm.$dd $hh:$mi';
}

void _showSnack(BuildContext context, String message, {Color? color}) {
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message), backgroundColor: color));
}

String _friendlyError(Object error) {
  if (error is FirebaseException && error.code == 'permission-denied') {
    return '권한이 없습니다. Firestore 규칙에서 방장의 수정 권한을 확인해주세요.';
  }
  return '오류가 발생했습니다: $error';
}

/// 호스트(모임 방장) 전용 페이지: 내가 연 모임을 한곳에서 관리합니다.
class HostPageScreen extends StatelessWidget {
  const HostPageScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return const Scaffold(body: Center(child: Text('로그인이 필요합니다.')));
    }

    final stream = FirebaseFirestore.instance
        .collection('meetings')
        .where('creatorId', isEqualTo: user.uid)
        .snapshots();

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text(
            '호스트 페이지',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: stream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text('모임을 불러오지 못했습니다.\n${snapshot.error}'));
            }
            if (!snapshot.hasData) {
              return const Center(
                child: CircularProgressIndicator(color: Colors.green),
              );
            }

            final docs = snapshot.data!.docs.toList()
              ..sort((a, b) {
                final aDate =
                    _readDate(a.data()['createdAt']) ?? DateTime(2000);
                final bDate =
                    _readDate(b.data()['createdAt']) ?? DateTime(2000);
                return bDate.compareTo(aDate);
              });
            final active = docs
                .where((d) => !_isMeetingEnded(d.data()))
                .toList();
            final ended = docs.where((d) => _isMeetingEnded(d.data())).toList();
            final totalGuests = docs.fold<int>(
              0,
              (total, doc) => total + _guestIds(doc.data()).length,
            );

            return Column(
              children: [
                _HostSummaryCard(
                  uid: user.uid,
                  totalCount: docs.length,
                  activeCount: active.length,
                  totalGuests: totalGuests,
                ),
                const TabBar(
                  labelColor: Colors.green,
                  unselectedLabelColor: Colors.grey,
                  indicatorColor: Colors.green,
                  tabs: [
                    Tab(text: '모집 중'),
                    Tab(text: '마감·종료'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _HostMeetingList(
                        docs: active,
                        emptyMessage: '모집 중인 모임이 없어요.\n지도에서 새로운 번개를 열어보세요!',
                      ),
                      _HostMeetingList(
                        docs: ended,
                        emptyMessage: '마감되거나 종료된 모임이 없어요.',
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _HostSummaryCard extends StatelessWidget {
  final String uid;
  final int totalCount;
  final int activeCount;
  final int totalGuests;

  const _HostSummaryCard({
    required this.uid,
    required this.totalCount,
    required this.activeCount,
    required this.totalGuests,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .snapshots(),
      builder: (context, snapshot) {
        final userData = snapshot.data?.data() ?? <String, dynamic>{};
        final nickname = (userData['displayName'] ?? '호스트').toString();
        final volt = (userData['mannerVolt'] as num?)?.toInt() ?? 0;

        return Container(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.green.shade50,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.workspace_premium, color: Colors.green),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$nickname 님의 호스트 활동',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Text(
                    '⚡ $volt V',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.green.shade800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  _stat('개설한 모임', '$totalCount'),
                  _stat('모집 중', '$activeCount'),
                  _stat('함께한 참여자', '$totalGuests명'),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _stat(String label, String value) {
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: const TextStyle(fontSize: 12, color: Colors.black54),
          ),
        ],
      ),
    );
  }
}

class _HostMeetingList extends StatelessWidget {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
  final String emptyMessage;

  const _HostMeetingList({required this.docs, required this.emptyMessage});

  @override
  Widget build(BuildContext context) {
    if (docs.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            emptyMessage,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.black54),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: docs.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final doc = docs[index];
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => HostMeetingManageScreen(meetingId: doc.id),
            ),
          ),
          child: MeetupCard(meetupData: doc.data()),
        );
      },
    );
  }
}

/// 모임 하나를 관리하는 화면: 정보 수정, 공지, 참여자 관리, 마감/삭제.
class HostMeetingManageScreen extends StatefulWidget {
  final String meetingId;

  const HostMeetingManageScreen({super.key, required this.meetingId});

  @override
  State<HostMeetingManageScreen> createState() =>
      _HostMeetingManageScreenState();
}

class _HostMeetingManageScreenState extends State<HostMeetingManageScreen> {
  bool _busy = false;

  DocumentReference<Map<String, dynamic>> get _meetingRef =>
      FirebaseFirestore.instance.collection('meetings').doc(widget.meetingId);

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) _showSnack(context, _friendlyError(e), color: Colors.red);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String content, String okLabel) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('취소'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(okLabel),
          ),
        ],
      ),
    );
    return result == true;
  }

  // ───────────────────────── 정보 수정 ─────────────────────────
  Future<void> _editMeeting(Map<String, dynamic> data) async {
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _EditMeetingSheet(data: data),
    );
    if (result == null || !mounted) return;

    await _run(() async {
      await _meetingRef.update({
        ...result,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      // 채팅방 제목도 같이 맞춰 둡니다. 실패해도 모임 수정은 유지합니다.
      try {
        await FirebaseFirestore.instance
            .collection('chatRooms')
            .doc(widget.meetingId)
            .update({
              'title': result['title'],
              'category': result['category'],
              'updatedAt': FieldValue.serverTimestamp(),
            });
      } catch (chatError) {
        debugPrint('[호스트 - 채팅방 제목 동기화 실패] $chatError');
      }
      if (mounted) {
        _showSnack(context, '모임 정보를 수정했습니다.', color: Colors.green);
      }
    });
  }

  // ───────────────────────── 공지 보내기 ─────────────────────────

  Future<void> _sendNotice() async {
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => const _HostNoticeDialog(),
    );

    final trimmed = text?.trim() ?? '';

    // 취소하거나 내용을 입력하지 않았다면 아무 작업도 하지 않습니다.
    if (trimmed.isEmpty || !mounted) return;

    await _run(() async {
      await ChatService().sendMessage(
        roomId: widget.meetingId,
        text: '📢 [방장 공지] $trimmed',
        type: 'notice',
      );

      if (mounted) {
        _showSnack(context, '채팅방에 공지를 보냈습니다.', color: Colors.green);
      }
    });
  }

  // ───────────────────────── 참여자 내보내기 ─────────────────────────
  Future<void> _kickParticipant(String targetUid, String nickname) async {
    final ok = await _confirm(
      '$nickname 님을 내보낼까요?',
      '모임과 채팅방에서 제외되며, 이 모임에 다시 참여할 수 없습니다.',
      '내보내기',
    );
    if (!ok || !mounted) return;

    await _run(() async {
      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final snapshot = await transaction.get(_meetingRef);
        final latest = snapshot.data();
        if (latest == null) throw StateError('모임이 이미 삭제되었습니다.');
        final participants = latest['participants'] is List
            ? List<dynamic>.from(latest['participants'] as List)
            : <dynamic>[];
        if (!participants.contains(targetUid)) return;
        final current =
            (latest['currentParticipants'] as num?)?.toInt() ??
            participants.length;
        transaction.update(_meetingRef, {
          'participants': FieldValue.arrayRemove([targetUid]),
          'currentParticipants': current > 1 ? current - 1 : 1,
          'kickedUsers': FieldValue.arrayUnion([targetUid]),
        });
      });
      try {
        await ChatService().removeMember(widget.meetingId, targetUid);
      } catch (chatError) {
        debugPrint('[호스트 - 채팅방 멤버 제외 실패] $chatError');
      }
      if (mounted) {
        _showSnack(context, '$nickname 님을 내보냈습니다.', color: Colors.grey[800]);
      }
    });
  }

  // ───────────────────────── 조기 마감 / 삭제 ─────────────────────────
  Future<void> _closeEarly() async {
    final ok = await _confirm('모임을 지금 마감할까요?', '신규 참여자 모집이 즉시 종료됩니다.', '조기 마감');
    if (!ok || !mounted) return;

    await _run(() async {
      await _meetingRef.update({
        'deadline': Timestamp.fromDate(
          DateTime.now().subtract(const Duration(seconds: 1)),
        ),
        'status': 'closed',
        'isClosed': true,
        'closedAt': FieldValue.serverTimestamp(),
        'closedBy': FirebaseAuth.instance.currentUser?.uid,
      });
      if (mounted) _showSnack(context, '모임을 마감했습니다.', color: Colors.green);
    });
  }

  Future<void> _deleteMeeting() async {
    final ok = await _confirm('모임을 삭제할까요?', '모임이 완전히 삭제되며 되돌릴 수 없습니다.', '삭제');
    if (!ok || !mounted) return;

    await _run(() async {
      await _meetingRef.delete();
      try {
        await ChatService().leaveRoom(widget.meetingId);
      } catch (chatError) {
        debugPrint('[호스트 - 모임 삭제 후 채팅방 정리 실패] $chatError');
      }
      if (!mounted) return;
      _showSnack(context, '모임을 삭제했습니다.', color: Colors.green);
      Navigator.of(context).pop();
    });
  }

  // ───────────────────────── UI ─────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          '모임 관리',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  color: Colors.green,
                ),
              )
            : null,
      ),
      body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _meetingRef.snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text('모임 정보를 불러오지 못했습니다.\n${snapshot.error}'));
          }
          if (!snapshot.hasData) {
            return const Center(
              child: CircularProgressIndicator(color: Colors.green),
            );
          }
          final data = snapshot.data!.data();
          if (data == null) {
            return const Center(child: Text('삭제되었거나 찾을 수 없는 모임입니다.'));
          }

          final ended = _isMeetingEnded(data);
          final guests = _guestIds(data);
          final current =
              (data['currentParticipants'] as num?)?.toInt() ??
              guests.length + 1;
          final max = (data['maxParticipants'] as num?)?.toInt() ?? 0;
          final startsAt = _readDate(data['startsAt']);
          final deadline = _readDate(data['deadline']);

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              _buildInfoCard(data, ended, current, max, startsAt, deadline),
              const SizedBox(height: 16),
              _sectionTitle('모임 관리'),
              _actionTile(
                icon: Icons.edit_note,
                title: '모임 정보 수정',
                subtitle: '제목 · 카테고리 · 설명 · 정원 · 시작 일시',
                onTap: () => _editMeeting(data),
              ),
              _actionTile(
                icon: Icons.campaign_outlined,
                title: '참여자에게 공지 보내기',
                subtitle: '채팅방에 방장 공지로 전송돼요',
                onTap: _sendNotice,
              ),
              const SizedBox(height: 16),
              _sectionTitle('참여자 관리 (${guests.length}명)'),
              if (guests.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    '아직 참여한 사람이 없어요.',
                    style: TextStyle(color: Colors.black54),
                  ),
                )
              else
                ...guests.map(
                  (uid) => _ParticipantRow(
                    uid: uid,
                    onKick: _busy ? null : _kickParticipant,
                  ),
                ),
              const SizedBox(height: 24),
              if (!ended)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _closeEarly,
                  icon: const Icon(Icons.flag_outlined),
                  label: const Text('모임 조기 마감'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.orange.shade800,
                    minimumSize: const Size.fromHeight(46),
                  ),
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _deleteMeeting,
                icon: const Icon(Icons.delete_outline),
                label: const Text('모임 삭제'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red,
                  minimumSize: const Size.fromHeight(46),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildInfoCard(
    Map<String, dynamic> data,
    bool ended,
    int current,
    int max,
    DateTime? startsAt,
    DateTime? deadline,
  ) {
    final title = (data['title'] ?? '제목 없음').toString();
    final category = (data['category'] ?? '기타').toString();
    final dong = (data['dong'] ?? data['region'] ?? '').toString();
    final description = (data['description'] ?? '').toString();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ended ? Colors.grey.shade100 : Colors.green.shade50,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: ended ? Colors.grey.shade300 : Colors.green.shade100,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  ended ? '마감' : '모집 중',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: ended ? Colors.grey.shade800 : Colors.green.shade800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            dong.isEmpty ? category : '$category · $dong',
            style: const TextStyle(color: Colors.black54, fontSize: 13),
          ),
          if (description.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(description),
          ],
          const SizedBox(height: 12),
          _infoRow(
            Icons.groups_outlined,
            max > 0 ? '$current / $max명 참여' : '$current명 참여',
          ),
          if (startsAt != null)
            _infoRow(Icons.event, '시작 ${_formatDateTime(startsAt)}'),
          if (deadline != null && !ended)
            _infoRow(
              Icons.timer_outlined,
              '모집 마감 ${_formatDateTime(deadline)}',
            ),
        ],
      ),
    );
  }

  Widget _infoRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Icon(icon, size: 16, color: Colors.black54),
          const SizedBox(width: 6),
          Text(text, style: const TextStyle(fontSize: 13)),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _actionTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      child: ListTile(
        leading: Icon(icon, color: Colors.green),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
        trailing: const Icon(Icons.chevron_right),
        enabled: !_busy,
        onTap: onTap,
      ),
    );
  }
}

class _ParticipantRow extends StatelessWidget {
  final String uid;
  final void Function(String uid, String nickname)? onKick;

  const _ParticipantRow({required this.uid, required this.onKick});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      future: FirebaseFirestore.instance.collection('users').doc(uid).get(),
      builder: (context, snapshot) {
        final userData = snapshot.data?.data() ?? <String, dynamic>{};
        final nickname = (userData['displayName'] ?? '이름 없는 사용자').toString();
        final photoUrl = (userData['photoUrl'] ?? '').toString();
        final ageGroup = (userData['ageGroup'] ?? '비공개').toString();
        final gender = (userData['gender'] ?? '비공개').toString();
        final volt = (userData['mannerVolt'] as num?)?.toInt() ?? 0;

        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: CircleAvatar(
            backgroundColor: Colors.green.shade50,
            backgroundImage: photoUrl.isNotEmpty
                ? NetworkImage(photoUrl)
                : null,
            child: photoUrl.isEmpty
                ? const Icon(Icons.person, color: Colors.green)
                : null,
          ),
          title: Text(
            snapshot.connectionState == ConnectionState.waiting
                ? '불러오는 중...'
                : nickname,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          subtitle: Text('$ageGroup · $gender · 매너 볼트 $volt V'),
          trailing: TextButton(
            onPressed: onKick == null ? null : () => onKick!(uid, nickname),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('내보내기'),
          ),
        );
      },
    );
  }
}

/// 모임 정보 수정 시트. 저장 시 Firestore에 쓸 필드 Map을 반환합니다.
class _EditMeetingSheet extends StatefulWidget {
  final Map<String, dynamic> data;

  const _EditMeetingSheet({required this.data});

  @override
  State<_EditMeetingSheet> createState() => _EditMeetingSheetState();
}

class _EditMeetingSheetState extends State<_EditMeetingSheet> {
  late final TextEditingController _title;
  late final TextEditingController _description;
  late String _category;
  late int _maxParticipants;
  late int _minParticipants;
  DateTime? _startsAt;

  @override
  void initState() {
    super.initState();
    final data = widget.data;
    _title = TextEditingController(text: (data['title'] ?? '').toString());
    _description = TextEditingController(
      text: (data['description'] ?? '').toString(),
    );
    final category = (data['category'] ?? '기타').toString();
    _category = _hostCategories.contains(category) ? category : '기타';
    final participants = data['participants'] is List
        ? (data['participants'] as List).length
        : 1;
    final current =
        (data['currentParticipants'] as num?)?.toInt() ?? participants;
    // 현재 인원보다 정원을 줄일 수는 없습니다.
    _minParticipants = current < 2 ? 2 : current;
    final max = (data['maxParticipants'] as num?)?.toInt() ?? 4;
    _maxParticipants = max < _minParticipants ? _minParticipants : max;
    _startsAt = _readDate(data['startsAt']);
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _pickStartsAt() async {
    final now = DateTime.now();
    final initial = _startsAt != null && _startsAt!.isAfter(now)
        ? _startsAt!
        : now;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(
        _startsAt ?? now.add(const Duration(hours: 1)),
      ),
    );
    if (time == null || !mounted) return;
    setState(() {
      _startsAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) {
      _showSnack(context, '제목을 입력해주세요.', color: Colors.orange);
      return;
    }

    final result = <String, dynamic>{
      'title': title,
      'category': _category,
      'description': _description.text.trim(),
      'maxParticipants': _maxParticipants,
    };

    final original = _readDate(widget.data['startsAt']);
    final startsAt = _startsAt;
    if (startsAt != null && startsAt != original) {
      if (!startsAt.isAfter(DateTime.now())) {
        _showSnack(context, '시작 일시는 현재보다 이후여야 합니다.', color: Colors.orange);
        return;
      }
      final deadline = _readDate(widget.data['deadline']);
      if (deadline != null && startsAt.isBefore(deadline)) {
        _showSnack(context, '시작 일시는 모집 마감 이후여야 합니다.', color: Colors.orange);
        return;
      }
      result['startsAt'] = Timestamp.fromDate(startsAt);
      // 모임 생성 시와 같은 규칙: 시작 3일 뒤 만료.
      result['expireAt'] = Timestamp.fromDate(
        startsAt.add(const Duration(days: 3)),
      );
    }

    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '모임 정보 수정',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _title,
              maxLength: 40,
              decoration: const InputDecoration(
                labelText: '제목',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: _hostCategories
                  .map(
                    (category) => ChoiceChip(
                      label: Text(category),
                      selected: _category == category,
                      selectedColor: Colors.green.shade100,
                      onSelected: (_) => setState(() => _category = category),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _description,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '설명',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Expanded(
                  child: Text('최대 인원', style: TextStyle(fontSize: 15)),
                ),
                IconButton(
                  onPressed: _maxParticipants > _minParticipants
                      ? () => setState(() => _maxParticipants--)
                      : null,
                  icon: const Icon(Icons.remove_circle_outline),
                ),
                Text(
                  '$_maxParticipants명',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                IconButton(
                  onPressed: _maxParticipants < 20
                      ? () => setState(() => _maxParticipants++)
                      : null,
                  icon: const Icon(Icons.add_circle_outline),
                ),
              ],
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event),
              title: Text(
                _startsAt == null
                    ? '시작 일시 설정'
                    : '시작 ${_formatDateTime(_startsAt!)}',
              ),
              subtitle: const Text('바꾸면 시작 30분 전 알림도 새 시간 기준으로 가요.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _pickStartsAt,
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(48),
              ),
              child: const Text(
                '저장',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 방장 공지 입력 다이얼로그
/// TextEditingController의 생성과 해제를 다이얼로그 자체에서 관리합니다.
class _HostNoticeDialog extends StatefulWidget {
  const _HostNoticeDialog({super.key});

  @override
  State<_HostNoticeDialog> createState() => _HostNoticeDialogState();
}

class _HostNoticeDialogState extends State<_HostNoticeDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    // 다이얼로그 위젯이 실제로 제거될 때 컨트롤러를 해제합니다.
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('참여자에게 공지 보내기'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLines: 4,
        maxLength: 300,
        decoration: const InputDecoration(
          hintText: '예) 10분 늦어요! 입구 앞에서 만나요.',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
          },
          child: const Text('취소'),
        ),
        ElevatedButton(
          onPressed: () {
            Navigator.of(context).pop(_controller.text);
          },
          child: const Text('보내기'),
        ),
      ],
    );
  }
}
