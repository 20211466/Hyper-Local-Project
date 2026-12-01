import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:google_generative_ai/google_generative_ai.dart'; 
import 'package:flutter_dotenv/flutter_dotenv.dart';

import '../services/chat_service.dart';
import '../services/meeting_notification_service.dart';
import '../services/meetup_waitlist_service.dart';
import '../services/report_service.dart';
import '../services/user_block_service.dart';
import '../screens/my_safety_center_screen.dart';

class _SafetyActionOutcome {
  final String action;
  final bool success;
  final String message;

  const _SafetyActionOutcome({
    required this.action,
    required this.success,
    required this.message,
  });
}


class ChatRoomScreen extends StatefulWidget {
  final String roomId;
  final String roomTitle;

  const ChatRoomScreen({
    super.key,
    required this.roomId,
    required this.roomTitle,
  });

  @override
  State<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends State<ChatRoomScreen> {
  final ChatService _chatService = ChatService();
  final TextEditingController _messageController = TextEditingController();

  bool _showEmojiPanel = false;
  
  // 내가 차단한 사용자 UID 목록. Firestore 변경을 실시간으로 반영합니다.
  List<String> _blockedUsers = <String>[];
  StreamSubscription<List<String>>? _blockedUsersSubscription;

  // 참여자 정보 탭의 프로필 조회 캐시
  String _participantCacheKey = '';
  Future<List<_ChatParticipant>>? _participantFuture;

  final List<String> _emojis = const [
    '😀', '😂', '😍', '👍', '🙏', '🔥', '🎉',
    '⚡', '🍔', '☕', '⚽', '📚', '🎮', '🐕',
  ];

  @override
  void initState() {
    super.initState();
    MeetingNotificationService.setActiveChatRoom(widget.roomId);
    _chatService.markAsRead(widget.roomId);
    _watchBlockedUsers();
  }

  // 차단/차단 해제는 다른 화면에서도 바뀔 수 있으므로 실시간으로 감시합니다.
  void _watchBlockedUsers() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    _blockedUsersSubscription = UserBlockService()
        .watchBlockedUsers(uid)
        .listen((blockedIds) {
          if (!mounted) return;
          setState(() => _blockedUsers = blockedIds);
        }, onError: (Object error) {
          debugPrint('[차단 목록 동기화 오류] $error');
        });
  }

  @override
  void dispose() {
    _blockedUsersSubscription?.cancel();
    MeetingNotificationService.clearActiveChatRoom(widget.roomId);
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _send({String type = 'text'}) async {
    final text = _messageController.text;
    if (text.trim().isEmpty) return;
    _messageController.clear();

    await _chatService.sendMessage(
      roomId: widget.roomId,
      text: text,
      type: type,
    );
    await _chatService.markAsRead(widget.roomId);
  }

  Future<void> _leaveChatAndMeeting() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    try {
      // 대기자가 있으면 대기 1번을 같은 트랜잭션에서 자동 승격합니다.
      final result = await MeetupWaitlistService().leaveMeeting(widget.roomId);
      if (result.status != 'left' && result.status != 'leftAndPromoted') {
        if (mounted) {
          _showCustomDialog(
            context,
            '모임 나가기',
            result.status == 'creatorCannotLeave'
                ? '모임 방장은 이 화면에서 나갈 수 없습니다.'
                : '모임 참여 상태를 확인할 수 없습니다. (${result.status})',
          );
        }
        return;
      }

      await _chatService.leaveRoom(widget.roomId);

      if (mounted) {
        Navigator.pop(context);
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.status == 'leftAndPromoted'
                  ? '모임 참여를 취소했습니다. 대기 1번 사용자가 자동 참여했습니다.'
                  : '모임 참여가 취소되었습니다.',
            ),
          ),
        );
      }
    } catch (e) {
      debugPrint('[채팅방 나가기 오류] $e');
      if (mounted) {
        _showCustomDialog(context, '오류', '모임 나가기에 실패했습니다.\n$e');
      }
    }
  }

  void _showExitDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('모임 나가기'),
        content: const Text('채팅방을 나가면 해당 모임의 참여도 자동으로 취소됩니다. 정말 나가시겠습니까?'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context), 
            child: const Text('아니요', style: TextStyle(color: Colors.grey)),
          ),
          TextButton(
            onPressed: _leaveChatAndMeeting, 
            child: const Text('예', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _triggerIcebreaker(BuildContext context) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(color: Colors.orange),
            SizedBox(width: 20),
            Expanded(child: Text("AI 요정이 눈치를 보는 중... 💡", style: TextStyle(fontWeight: FontWeight.bold))),
          ],
        ),
      ),
    );

    try {
      final meetingDoc = await FirebaseFirestore.instance.collection('meetings').doc(widget.roomId).get();
      final meetingData = meetingDoc.data();
      if (meetingData == null) {
        if (context.mounted) {
          Navigator.pop(context);
          _showCustomDialog(context, "오류", "모임 정보를 불러올 수 없습니다.");
        }
        return;
      }
      
      final category = meetingData['category'] ?? '모임';
      final title = meetingData['title'] ?? '';
      final List<dynamic> participants = meetingData['participants'] ?? [];

      List<String> mbtiList = [];
      for (var uid in participants.take(5)) {
        try {
          final userDoc = await FirebaseFirestore.instance.collection('users').doc(uid).get();
          final mbti = (userDoc.data() as Map<String, dynamic>?)?['mbti'] ?? '비공개';
          if (mbti != '비공개') mbtiList.add(mbti);
        } catch (e) {
          print("MBTI 수집 실패(무시하고 진행): $e");
        }
      }

      final model = GenerativeModel(
        model: 'gemini-3.6-flash',
        apiKey: dotenv.env['GEMINI_API_KEY'] ?? '',
      );

      final prompt = """
      너는 동네 번개 모임 채팅방의 발랄한 'AI 요정'이야.
      채팅방에 정적이 흘러서 분위기를 띄워야 해! 참여자들의 MBTI 조합과 모임 주제를 보고, 다같이 대답하기 좋은 재미있는 첫 질문(아이스브레이킹)을 딱 1개만 던져줘.
      - 모임 주제: [$category] $title
      - 참여자 MBTI 조합: ${mbtiList.isNotEmpty ? mbtiList.join(', ') : '정보 없음'}
      
      규칙:
      1. 첫 문장은 "안녕하세요! AI 요정입니다 🧚✨" 로 고정해.
      2. MBTI 조합을 재치있게 언급해.
      3. 절대 3문장을 넘기지 말고 친근한 반말로 해줘.
      """;

      final response = await model.generateContent([Content.text(prompt)]).timeout(
        const Duration(seconds: 25),
      );
      
      final icebreakerText = response.text ?? '여러분, 오늘 저녁 메뉴로 뭐 드실 건가요? 😊';

      try {
        final roomRef = FirebaseFirestore.instance.collection('chatRooms').doc(widget.roomId);
        
        await roomRef.collection('messages').add({
          'text': icebreakerText,
          'senderId': 'ai_fairy',
          'senderName': '🧚 AI 요정',
          'createdAt': FieldValue.serverTimestamp(), 
          'type': 'text',
        });

        await roomRef.set({
          'lastMessage': icebreakerText,
          'lastMessageAt': FieldValue.serverTimestamp(),
          'lastSenderId': 'ai_fairy',
        }, SetOptions(merge: true));

      } catch (dbError) {
        print("🚨 DB 저장 실패: $dbError");
      }

      if (context.mounted) Navigator.pop(context); 

    } catch (e) {
      if (context.mounted) {
        Navigator.pop(context);
        _showCustomDialog(context, "에러", "요정이 멈춘 이유:\n$e");
      }
    }
  }

  Future<void> _showChatSummary(BuildContext context) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(color: Colors.purple),
            SizedBox(width: 20),
            Expanded(child: Text("AI가 대화 내용을 요약 중입니다... 🪄", style: TextStyle(fontWeight: FontWeight.bold))),
          ],
        ),
      ),
    );

    try {
      final querySnapshot = await FirebaseFirestore.instance
          .collection('chatRooms') 
          .doc(widget.roomId) 
          .collection('messages')
          .orderBy('createdAt', descending: true) 
          .limit(30)
          .get();

      if (querySnapshot.docs.isEmpty) {
        Navigator.pop(context); 
        _showCustomDialog(context, "알림", "아직 나누어진 대화가 없어요! 첫 대화를 시작해 보세요 💬");
        return;
      }

      StringBuffer chatBuffer = StringBuffer();
      for (var doc in querySnapshot.docs.reversed) {
        final data = doc.data();
        final sender = data['senderName'] ?? '익명';
        final message = data['text'] ?? '';
        chatBuffer.writeln('$sender: $message');
      }

      final model = GenerativeModel(
        model: 'gemini-3.6-flash',
        apiKey: dotenv.env['GEMINI_API_KEY'] ?? '', 
      );

      final prompt = """
      너는 번개 모임 채팅방의 센스 있는 AI 매니저야.
      아래의 최근 채팅 내용을 바탕으로, 늦게 들어온 참여자를 위해 핵심 내용을 3가지로 압축해서 요약해 줘.
      - 말투는 친근하고 유쾌하게 (~요, ~임!)
      - 마크다운이나 특수문자 과도한 사용 금지. 오직 텍스트 위주로 깔끔하게.
      
      [채팅 내용]
      ${chatBuffer.toString()}
      """;

      final response = await model.generateContent([Content.text(prompt)]);
      final summaryText = response.text ?? '요약을 생성하지 못했어요 🥲';

      if (!context.mounted) return;
      Navigator.pop(context); 

      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Row(
            children: [
              Icon(Icons.auto_awesome, color: Colors.purple),
              SizedBox(width: 8),
              Text("AI 늦참 요약 봇", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            ],
          ),
          content: Text(
            summaryText,
            style: const TextStyle(fontSize: 15, height: 1.5, color: Colors.black87),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.purple, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(context),
              child: const Text("확인 완료! 👍"),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      Navigator.pop(context); 
      _showCustomDialog(context, "에러", "요약을 불러오는 데 실패했습니다: $e");
    }
  }

  void _showCustomDialog(BuildContext context, String title, String content) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        content: Text(content),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text("확인")),
        ],
      ),
    );
  }

  Widget _buildBadge(String text, MaterialColor color) {
    if (text == '비공개') return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color[50],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color[200]!),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: color[700]),
      ),
    );
  }

  Future<void> _unblockUser(String targetUid, String targetName) async {
    try {
      await UserBlockService().unblockUser(targetUid);
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$targetName님의 차단을 해제했습니다.')),
      );
    } catch (error) {
      if (!mounted) return;
      _showCustomDialog(context, '차단 해제 실패', '차단을 해제하지 못했습니다.\n$error');
    }
  }

  Future<void> _showSafetyActionDialog(
    String targetUid,
    String targetName, {
    required String action,
  }) async {
    // 프로필에서 누른 버튼에 맞춰 차단 또는 신고 중 한 가지 작업만 진행합니다.
    if (action != 'block' && action != 'report') return;
    final isBlockAction = action == 'block';
    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser == null) {
      _showCustomDialog(context, '로그인 필요', '로그인 후 이용해 주세요.');
      return;
    }
    if (targetUid.isEmpty || targetUid == currentUser.uid || targetUid == 'ai_fairy') {
      _showCustomDialog(context, '처리할 수 없음', '본인 또는 AI 요정은 신고·차단할 수 없습니다.');
      return;
    }

    final reasons = ReportService.allowedCategories;
    String selectedReason = reasons.first;
    final descriptionController = TextEditingController();
    bool submitting = false;

    final outcome = await showDialog<_SafetyActionOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('$targetName ${isBlockAction ? '차단' : '신고'}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(isBlockAction
                    ? '차단 사유를 선택하고 상세 내용을 입력해 주세요.'
                    : '신고 사유를 선택하고 상세 내용을 입력해 주세요.'),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: selectedReason,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '사유',
                    border: OutlineInputBorder(),
                  ),
                  items: reasons.map((reason) => DropdownMenuItem(
                    value: reason,
                    child: Text(reason),
                  )).toList(),
                  onChanged: submitting ? null : (value) {
                    if (value != null) setDialogState(() => selectedReason = value);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: descriptionController,
                  maxLines: 3,
                  maxLength: 500,
                  enabled: !submitting,
                  decoration: const InputDecoration(
                    labelText: '상세 사유 (선택)',
                    hintText: '어떤 일이 있었는지 적어 주세요.',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '차단은 내 채팅 화면에서 상대방의 메시지를 숨깁니다. 신고는 관리자 검토 후에만 누적 제재에 반영됩니다. 동일한 사람의 반복 차단은 중복 집계되지 않습니다.',
                  style: TextStyle(fontSize: 11, color: Colors.black54, height: 1.4),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(dialogContext),
              child: const Text('취소'),
            ),
            if (isBlockAction)
              OutlinedButton.icon(
                onPressed: submitting ? null : () async {
                  setDialogState(() => submitting = true);
                  try {
                    final blockResult = await UserBlockService().blockUser(
                      targetUid: targetUid,
                      meetingId: widget.roomId,
                      category: selectedReason,
                      description: descriptionController.text.trim(),
                    );
                    final message = blockResult.alreadyBlocked
                        ? '이미 차단 중인 사용자입니다.'
                        : blockResult.firstCountedBlock
                            ? '차단했습니다. 이번 기록은 서로 다른 차단자 수에 1회 반영됩니다. 메시지는 내 화면에서 숨겨집니다.'
                            : '차단했습니다. 이전 차단 기록이 있어 누적 차단 횟수는 추가되지 않습니다. 메시지는 내 화면에서 숨겨집니다.';
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext, _SafetyActionOutcome(
                        action: 'block', success: true, message: message,
                      ));
                    }
                  } catch (error, stackTrace) {
                    debugPrint('[차단 처리 실패] $error');
                    debugPrintStack(stackTrace: stackTrace);
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext, _SafetyActionOutcome(
                        action: 'block', success: false, message: error.toString(),
                      ));
                    }
                  }
                },
                icon: submitting
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.block),
                label: const Text('차단하기'),
              ),
            if (!isBlockAction)
              ElevatedButton.icon(
                onPressed: submitting ? null : () async {
                  setDialogState(() => submitting = true);
                  try {
                    final status = await ReportService().submitReport(
                    meetingId: widget.roomId,
                    reportedId: targetUid,
                    category: selectedReason,
                    description: descriptionController.text.trim(),
                  );
                  final success = status == 'submitted' || status == 'alreadyReported';
                  final message = status == 'submitted'
                      ? '신고가 접수되었습니다. 관리자 검토가 끝나면 내 신고 내역에서 결과를 확인할 수 있습니다.'
                      : status == 'alreadyReported'
                          ? '같은 모임에서 이 사용자를 이미 신고한 기록이 있습니다. 중복 접수하지 않았습니다.'
                          : _reportFailureMessage(status, null);
                  if (dialogContext.mounted) {
                    Navigator.pop(dialogContext, _SafetyActionOutcome(
                      action: 'report', success: success, message: message,
                    ));
                  }
                } catch (error, stackTrace) {
                  debugPrint('[신고 접수 실패] $error');
                  debugPrintStack(stackTrace: stackTrace);
                  if (dialogContext.mounted) {
                    Navigator.pop(dialogContext, _SafetyActionOutcome(
                      action: 'report', success: false, message: error.toString(),
                    ));
                  }
                }
              },
              icon: submitting
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.flag_outlined),
              label: const Text('신고하기'),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            ),
          ],
        ),
      ),
    );
    descriptionController.dispose();

    if (outcome == null || !mounted) return;
    // 사유 입력창과 참여자 프로필 창을 닫고 처리 결과를 알립니다.
    Navigator.of(context).pop();
    await showDialog<void>(
      context: context,
      builder: (resultContext) => AlertDialog(
        title: Text(outcome.success
            ? (outcome.action == 'block' ? '차단 완료' : '신고 접수')
            : (outcome.action == 'block' ? '차단 실패' : '신고 실패')),
        content: Text(outcome.message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(resultContext),
            child: const Text('닫기'),
          ),
          if (outcome.success && outcome.action == 'report')
            ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(resultContext);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MySafetyCenterScreen(initialTab: 1)),
                );
              },
              icon: const Icon(Icons.receipt_long),
              label: const Text('내 신고 내역'),
            ),
        ],
      ),
    );
  }

  String _reportFailureMessage(String status, String? error) {
    final message = switch (status) {
      'notMeetingMember' => '신고자와 신고 대상자가 해당 모임의 참여자로 확인되지 않습니다.',
      'profileMissing' => '신고자 또는 대상자의 사용자 정보가 없습니다.',
      'meetingMissing' => '모임 정보가 삭제되어 신고할 수 없습니다.',
      'selfReport' => '본인은 신고할 수 없습니다.',
      'alreadyReported' => '같은 모임에서 이미 신고한 기록이 있습니다.',
      _ => '신고 접수에 실패했습니다. ($status)',
    };
    return error == null ? message : '$message\n$error';
  }

  void _showUserProfileDialog(String targetUid) {
    // Firestore에서 가져온 UID와 로그인 UID를 공백 제거 후 비교합니다.
    final normalizedTargetUid = targetUid.trim();
    final currentUid = FirebaseAuth.instance.currentUser?.uid.trim();
    if (normalizedTargetUid == 'ai_fairy' || normalizedTargetUid.isEmpty) return;

    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            future: FirebaseFirestore.instance.collection('users').doc(normalizedTargetUid).get(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SizedBox(
                  height: 200,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snapshot.hasError) {
                return const SizedBox(
                  height: 200,
                  child: Center(child: Text('사용자 정보를 불러오지 못했습니다.')),
                );
              }

              final userData = snapshot.data?.data();
              if (userData == null) {
                return const SizedBox(
                  height: 200,
                  child: Center(child: Text('유저 정보를 찾을 수 없습니다.')),
                );
              }

              final nickname = (userData['displayName'] ?? '이름 없음').toString();
              final photoUrl = userData['photoUrl']?.toString();
              final ageGroup = (userData['ageGroup'] ?? '비공개').toString();
              final gender = (userData['gender'] ?? '비공개').toString();
              final mbti = (userData['mbti'] ?? '비공개').toString();
              final mannerVolt = (userData['mannerVolt'] ?? 0).toString();
              final isMe = currentUid != null && normalizedTargetUid == currentUid;
              final isBlocked = _blockedUsers.contains(normalizedTargetUid);

              return ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(dialogContext).size.height * 0.82,
                  maxWidth: 420,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                    CircleAvatar(
                      radius: 45,
                      backgroundColor: Colors.green[50],
                      backgroundImage: photoUrl != null && photoUrl.isNotEmpty
                          ? NetworkImage(photoUrl)
                          : null,
                      child: photoUrl == null || photoUrl.isEmpty
                          ? const Icon(Icons.person, color: Colors.green, size: 45)
                          : null,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      nickname,
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _buildBadge(ageGroup, Colors.blue),
                        _buildBadge(gender, Colors.pink),
                        _buildBadge(mbti, Colors.purple),
                        _buildBadge('⚡ $mannerVolt V', Colors.orange),
                      ],
                    ),
                    const SizedBox(height: 20),
                    // 차단/신고 버튼은 참여자 프로필에 항상 표시합니다.
                    // 본인 프로필이면 자기 자신을 차단하거나 신고할 수 없도록 비활성화합니다.
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: isMe
                            ? null
                            : isBlocked
                                ? () => _unblockUser(normalizedTargetUid, nickname)
                                : () => _showSafetyActionDialog(
                                      normalizedTargetUid,
                                      nickname,
                                      action: 'block',
                                    ),
                        icon: Icon(isBlocked ? Icons.lock_open : Icons.block),
                        label: Text(
                          isMe
                              ? '본인 계정은 차단할 수 없습니다'
                              : isBlocked
                                  ? '차단 해제'
                                  : '차단하기',
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: isBlocked ? Colors.green : Colors.deepOrange,
                          side: BorderSide(
                            color: isBlocked ? Colors.green : Colors.deepOrange,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: isMe
                            ? null
                            : () => _showSafetyActionDialog(
                                  normalizedTargetUid,
                                  nickname,
                                  action: 'report',
                                ),
                        icon: const Icon(Icons.flag_outlined),
                        label: Text(isMe ? '본인 계정은 신고할 수 없습니다' : '신고하기'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: Colors.grey.shade300,
                          disabledForegroundColor: Colors.black54,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        child: const Text('닫기'),
                      ),
                    ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildAvatar(String senderId, String senderName, bool isAiFairy) {
    return GestureDetector(
      onTap: () => _showUserProfileDialog(senderId), 
      child: Column(
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: isAiFairy ? Colors.orange[100] : Colors.green[100],
            child: Icon(
              isAiFairy ? Icons.auto_awesome : Icons.person, 
              size: 20, 
              color: isAiFairy ? Colors.orange : Colors.green[700]
            ),
          ),
        ],
      ),
    );
  }

  Future<List<_ChatParticipant>> _fetchChatParticipants(
    List<String> participantIds,
    String creatorId,
  ) async {
    final snapshots = await Future.wait(
      participantIds.map((uid) => FirebaseFirestore.instance.collection('users').doc(uid).get()),
    );
    return List<_ChatParticipant>.generate(participantIds.length, (index) {
      final uid = participantIds[index];
      final data = snapshots[index].data() ?? <String, dynamic>{};
      return _ChatParticipant(
        uid: uid,
        data: data,
        isHost: uid == creatorId,
      );
    });
  }

  Widget _buildParticipantsTab() {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('meetings').doc(widget.roomId).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: Text('참여자 정보를 불러오지 못했습니다.\n${snapshot.error}', textAlign: TextAlign.center));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator(color: Colors.green));
        }
        final meetingData = snapshot.data!.data();
        if (meetingData == null) {
          return const Center(child: Text('모임 정보를 찾을 수 없습니다.'));
        }

        final creatorId = (meetingData['creatorId'] ?? '').toString();
        final rawParticipants = meetingData['participants'];
        final participantIds = rawParticipants is List
            ? rawParticipants.map((value) => value.toString()).where((uid) => uid.isNotEmpty).toSet().toList()
            : <String>[];
        if (creatorId.isNotEmpty && !participantIds.contains(creatorId)) {
          participantIds.insert(0, creatorId);
        }
        final cacheKey = '${creatorId}|${participantIds.join(',')}';
        if (_participantFuture == null || _participantCacheKey != cacheKey) {
          _participantCacheKey = cacheKey;
          _participantFuture = _fetchChatParticipants(participantIds, creatorId);
        }

        return FutureBuilder<List<_ChatParticipant>>(
          future: _participantFuture,
          builder: (context, membersSnapshot) {
            if (membersSnapshot.hasError) {
              return Center(child: Text('회원 정보를 불러오지 못했습니다.\n${membersSnapshot.error}', textAlign: TextAlign.center));
            }
            if (!membersSnapshot.hasData) {
              return const Center(child: CircularProgressIndicator(color: Colors.green));
            }
            final members = membersSnapshot.data!;
            final currentCount = (meetingData['currentParticipants'] as num?)?.toInt() ?? members.length;
            final maxCount = (meetingData['maxParticipants'] as num?)?.toInt() ?? 0;
            return Column(
              children: [
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.groups_rounded, color: Colors.green, size: 28),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('모임 참여자', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                            const SizedBox(height: 3),
                            Text(maxCount > 0 ? '$currentCount / $maxCount명 참여 중' : '$currentCount명 참여 중', style: const TextStyle(color: Colors.black54, fontSize: 13)),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '참여자 새로고침',
                        onPressed: () => setState(() {
                          _participantCacheKey = '';
                          _participantFuture = null;
                        }),
                        icon: const Icon(Icons.refresh, color: Colors.green),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: members.isEmpty
                      ? const Center(child: Text('아직 참여자가 없습니다.'))
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                          itemCount: members.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final member = members[index];
                            final data = member.data;
                            final name = (data['displayName'] ?? data['nickname'] ?? '이름 없음').toString();
                            final photoUrl = (data['photoUrl'] ?? '').toString();
                            final mbti = (data['mbti'] ?? '비공개').toString();
                            final ageGroup = (data['ageGroup'] ?? '비공개').toString();
                            final gender = (data['gender'] ?? '비공개').toString();
                            final mannerVolt = (data['mannerVolt'] ?? 0).toString();
                            return Card(
                              elevation: 1,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                leading: CircleAvatar(
                                  radius: 24,
                                  backgroundColor: Colors.green.shade50,
                                  backgroundImage: photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null,
                                  child: photoUrl.isEmpty ? const Icon(Icons.person, color: Colors.green) : null,
                                ),
                                title: Row(
                                  children: [
                                    Flexible(child: Text(name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold))),
                                    if (member.isHost) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                        decoration: BoxDecoration(color: Colors.orange.shade50, borderRadius: BorderRadius.circular(8)),
                                        child: const Text('방장', style: TextStyle(color: Colors.deepOrange, fontSize: 11, fontWeight: FontWeight.bold)),
                                      ),
                                    ],
                                  ],
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 5),
                                  child: Text('MBTI $mbti  ·  $ageGroup  ·  $gender\n매너 볼트 $mannerVolt V', style: const TextStyle(height: 1.5, fontSize: 12)),
                                ),
                                isThreeLine: true,
                                trailing: const Tooltip(
                                  message: '프로필 보기 · 신고 및 차단',
                                  child: Icon(Icons.chevron_right, color: Colors.grey),
                                ),
                                // 참여자를 누르면 프로필이 열리고, 프로필 안에서 차단/신고할 수 있습니다.
                                onTap: () => _showUserProfileDialog(member.uid),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildChatTab(String? uid) {
    return Column(
        children: [
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _chatService.messagesStream(widget.roomId),
              builder: (context, snapshot) {
                if (snapshot.hasError) return Center(child: Text('오류: ${snapshot.error}'));
                if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());

                final allMessages = snapshot.data!.docs;
                if (allMessages.isEmpty) {
                  return const Center(
                    child: Text('첫 메시지를 보내보세요!', style: TextStyle(color: Colors.black54)),
                  );
                }

                // 차단한 사용자의 메시지는 내 화면에서만 숨깁니다. 다른 참여자에게는 그대로 보입니다.
                final messages = allMessages.where((message) {
                  final senderId = (message.data()['senderId'] ?? '').toString();
                  return !_blockedUsers.contains(senderId);
                }).toList();

                if (messages.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        '차단한 사용자의 메시지는 숨겨져 있습니다.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.black54),
                      ),
                    ),
                  );
                }

                WidgetsBinding.instance.addPostFrameCallback((_) {
                  _chatService.markAsRead(widget.roomId);
                });

                return ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final data = messages[index].data();
                    final isMe = data['senderId'] == uid;
                    final senderId = (data['senderId'] ?? '').toString();
                    final text = data['text'] ?? '';
                    final senderName = data['senderName'] ?? '익명';
                    final type = data['type'] ?? 'text';
                    final isAiFairy = senderId == 'ai_fairy';

                    return Container(
                      margin: const EdgeInsets.only(bottom: 20),
                      child: Row(
                        mainAxisAlignment: isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!isMe) _buildAvatar(senderId, senderName, isAiFairy),
                          if (!isMe) const SizedBox(width: 8),

                          Flexible(
                            child: Column(
                              crossAxisAlignment: isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                              children: [
                                if (!isMe)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4, left: 4),
                                    child: Text(
                                      senderName, 
                                      style: TextStyle(
                                        fontSize: 13, 
                                        fontWeight: FontWeight.bold, 
                                        color: isAiFairy ? Colors.orange[800] : Colors.black54
                                      )
                                    ),
                                  ),
                                
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                  decoration: BoxDecoration(
                                    color: isMe ? Colors.green : (isAiFairy ? Colors.orange[50] : Colors.white),
                                    borderRadius: BorderRadius.only(
                                      topLeft: const Radius.circular(20),
                                      topRight: const Radius.circular(20),
                                      bottomLeft: Radius.circular(isMe ? 20 : 4), 
                                      bottomRight: Radius.circular(isMe ? 4 : 20),
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withOpacity(0.05),
                                        blurRadius: 5,
                                        offset: const Offset(0, 2),
                                      )
                                    ],
                                    border: isAiFairy ? Border.all(color: Colors.orange[300]!, width: 1) : null,
                                  ),
                                  child: Text(
                                    text,
                                    style: TextStyle(
                                      color: isMe ? Colors.white : Colors.black87,
                                      fontSize: type == 'emoji' ? 28 : 15,
                                      height: 1.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),

                          if (isMe) const SizedBox(width: 8),
                          if (isMe) _buildAvatar(senderId, senderName, false),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
          
          if (_showEmojiPanel)
            Container(
              height: 96,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: Colors.grey[50],
              child: GridView.count(
                crossAxisCount: 7,
                childAspectRatio: 1.2,
                children: _emojis.map((emoji) {
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () async {
                      _messageController.text = emoji;
                      await _send(type: 'emoji');
                    },
                    child: Center(child: Text(emoji, style: const TextStyle(fontSize: 26))),
                  );
                }).toList(),
              ),
            ),

          StreamBuilder<DocumentSnapshot>(
            stream: FirebaseFirestore.instance.collection('meetings').doc(widget.roomId).snapshots(),
            builder: (context, snapshot) {
              bool isExpired = false;
              if (snapshot.hasData && snapshot.data!.exists) {
                final data = snapshot.data!.data() as Map<String, dynamic>?;
                if (data != null && data['deadline'] != null) {
                  final deadline = (data['deadline'] as Timestamp).toDate();
                  if (DateTime.now().isAfter(deadline)) {
                    isExpired = true;
                  }
                }
              }

              if (isExpired) {
                return SafeArea(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    color: Colors.grey[200],
                    child: const Text(
                      '종료된 번개의 채팅방입니다. 더 이상 메시지를 보낼 수 없습니다.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.black54, fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                  ),
                );
              }

              return SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 10, offset: const Offset(0, -2))],
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        icon: Icon(_showEmojiPanel ? Icons.keyboard : Icons.emoji_emotions_outlined),
                        color: Colors.green,
                        onPressed: () {
                          setState(() {
                            _showEmojiPanel = !_showEmojiPanel;
                          });
                        },
                      ),
                      Expanded(
                        child: TextField(
                          controller: _messageController,
                          minLines: 1,
                          maxLines: 4,
                          decoration: InputDecoration(
                            hintText: '메시지를 입력하세요',
                            filled: true,
                            fillColor: Colors.grey[100],
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: BorderSide.none,
                            ),
                          ),
                          onTap: () {
                            if (_showEmojiPanel) {
                              setState(() => _showEmojiPanel = false);
                            }
                          },
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.send),
                        color: Colors.green,
                        onPressed: _send,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      );
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: Colors.grey[50],
        appBar: AppBar(
          title: Text(widget.roomTitle, style: const TextStyle(fontWeight: FontWeight.bold)),
          backgroundColor: Colors.green,
          foregroundColor: Colors.white,
          elevation: 1,
          bottom: const TabBar(
            indicatorColor: Colors.white,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            tabs: [
              Tab(icon: Icon(Icons.chat_bubble_outline), text: '채팅'),
              Tab(icon: Icon(Icons.people_alt_outlined), text: '참여자 정보'),
            ],
          ),
          actions: [
          IconButton(
            icon: const Icon(Icons.lightbulb_outline, color: Colors.yellowAccent),
            tooltip: 'AI 아이스브레이킹',
            onPressed: () => _triggerIcebreaker(context),
          ),
          IconButton(
            icon: const Icon(Icons.auto_awesome),
            tooltip: 'AI 채팅 요약',
            onPressed: () => _showChatSummary(context),
          ),
          IconButton(
            icon: const Icon(Icons.exit_to_app),
            tooltip: '나가기',
            onPressed: _showExitDialog,
          ),
        ],
        ),
        body: TabBarView(
          children: [
            _buildChatTab(uid),
            _buildParticipantsTab(),
          ],
        ),
      ),
    );
  }

}

class _ChatParticipant {
  final String uid;
  final Map<String, dynamic> data;
  final bool isHost;

  const _ChatParticipant({
    required this.uid,
    required this.data,
    required this.isHost,
  });
}
