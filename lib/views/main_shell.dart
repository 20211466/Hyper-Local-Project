import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../models/gathering_model.dart';
import '../screens/host_page_screen.dart';
import '../screens/my_meetups_screen.dart';
import '../services/chat_service.dart';
import '../services/meeting_notification_service.dart';
import 'chat_list_screen.dart';
import 'chat_room_screen.dart';
import 'gathering_detail_screen.dart';
import 'gathering_list_screen.dart';
import 'map_screen.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _selectedIndex = 0;

  late final MeetingNotificationService _notificationService;
  bool _openingMeeting = false;

  final List<Widget> _screens = [
    const MapScreen(),
    GatheringListScreen(),
    ChatListScreen(),
    const HostPageScreen(),
    const MyMeetupsScreen(),
  ];

  @override
  void initState() {
    super.initState();

    // 모임 알림과 채팅 알림을 함께 처리합니다.
    _notificationService = MeetingNotificationService(
      onOpenMeeting: (meetingId) {
        unawaited(_openMeetingFromNotification(meetingId));
      },
      onOpenChatRoom: (roomId) {
        unawaited(_openChatRoomFromNotification(roomId));
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_notificationService.initialize());
      }
    });
  }

  // 알림을 누르면 해당 모임 상세 화면으로 이동합니다.
  Future<void> _openMeetingFromNotification(String meetingId) async {
    if (!mounted || _openingMeeting) return;

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    _openingMeeting = true;

    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('meetings')
          .doc(meetingId)
          .get();

      if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }

      final data = snapshot.data();

      if (!snapshot.exists ||
          data == null ||
          data['isCancelled'] == true ||
          ['cancelled', 'canceled', 'deleted'].contains(data['status'])) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('삭제되거나 취소된 모임입니다.')));
        return;
      }

      final gathering = Gathering(
        title: (data['title'] ?? '제목 없음').toString(),
        location: (data['dong'] ?? data['region'] ?? '지도 표시 지점').toString(),
        date: (data['time'] ?? '시간 미정').toString(),
        description: (data['description'] ?? '상세 설명이 없습니다.').toString(),
      );

      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => GatheringDetailScreen(
            gathering: gathering,
            meetupData: data,
            meetingId: meetingId,
          ),
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('[알림에서 모임 열기 실패] $error');
      debugPrintStack(stackTrace: stackTrace);

      if (!mounted) return;

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('알림의 모임 정보를 불러오지 못했습니다.')));
    } finally {
      _openingMeeting = false;
    }
  }

  // 채팅 알림을 누르면 해당 채팅방으로 이동합니다.
  Future<void> _openChatRoomFromNotification(String roomId) async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;

      final snapshot = await FirebaseFirestore.instance
          .collection('chatRooms')
          .doc(roomId)
          .get();

      if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }

      final data = snapshot.data();
      final members = data?['members'];

      if (!snapshot.exists ||
          data == null ||
          members is! List ||
          !members.contains(uid)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('해당 채팅방을 찾을 수 없거나 현재 참여 중인 방이 아닙니다.')),
        );
        return;
      }

      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ChatRoomScreen(
            roomId: roomId,
            roomTitle: (data['title'] ?? '모임 채팅').toString(),
          ),
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('[알림에서 채팅방 열기 실패] $error');
      debugPrintStack(stackTrace: stackTrace);

      if (!mounted) return;

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('채팅방을 열지 못했습니다.')));
    }
  }

  @override
  void dispose() {
    unawaited(_notificationService.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _screens[_selectedIndex],
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        currentIndex: _selectedIndex,
        selectedItemColor: Colors.green,
        unselectedItemColor: Colors.grey,
        onTap: (index) {
          setState(() {
            _selectedIndex = index;
          });
        },
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.map), label: '지도'),
          BottomNavigationBarItem(icon: Icon(Icons.list), label: '모임 목록'),
          BottomNavigationBarItem(icon: _ChatTabIcon(), label: '채팅'),
          BottomNavigationBarItem(
            icon: Icon(Icons.workspace_premium_outlined),
            label: '호스트',
          ),
          BottomNavigationBarItem(icon: Icon(Icons.person), label: '내 정보'),
        ],
      ),
    );
  }
}

class _ChatTabIcon extends StatelessWidget {
  const _ChatTabIcon();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: ChatService().totalUnreadCountStream(),
      builder: (context, snapshot) {
        final count = snapshot.data ?? 0;

        return Stack(
          clipBehavior: Clip.none,
          children: [
            const Icon(Icons.chat),
            if (count > 0)
              Positioned(
                right: -8,
                top: -6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.red,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    count > 99 ? '99+' : '$count',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
