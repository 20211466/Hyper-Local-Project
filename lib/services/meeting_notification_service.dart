import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// FCM 메시지를 수신하고, 알림을 누르면 해당 모임 상세 화면으로 이동시킵니다.
/// 모임 알림 발송 자체는 Firebase Functions가 담당합니다.
class MeetingNotificationService {
  static Future<void> _previousCleanup = Future<void>.value();
  static String? _activeChatRoomId;

  /// 현재 화면에서 보고 있는 채팅방 ID를 저장합니다.
  static void setActiveChatRoom(String roomId) {
    _activeChatRoomId = roomId;
  }

  /// 해당 채팅방을 벗어날 때 현재 채팅방 표시를 해제합니다.
  static void clearActiveChatRoom(String roomId) {
    if (_activeChatRoomId == roomId) _activeChatRoomId = null;
  }

  final void Function(String meetingId) onOpenMeeting;
  final void Function(String roomId)? onOpenChatRoom;
  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Set<String> _shown = {};

  bool _disposed = false;
  bool _initializing = false;
  String? _uid;
  String? _token;

  MeetingNotificationService({
    required this.onOpenMeeting,
    this.onOpenChatRoom,
  });

  bool get _active =>
      !_disposed && FirebaseAuth.instance.currentUser?.uid == _uid;

  Future<void> initialize() async {
    if (_initializing || _disposed) return;
    _initializing = true;

    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      _initializing = false;
      return;
    }

    _uid = FirebaseAuth.instance.currentUser?.uid;
    if (_uid == null) {
      _initializing = false;
      return;
    }

    try {
      // 계정 전환 시 이전 계정 토큰 정리가 끝난 뒤 새 토큰을 등록합니다.
      await _previousCleanup;
      if (!_active) return;

      await _local.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (response) {
          final payload = response.payload;
          if (payload == null) return;
          try {
            final decoded = jsonDecode(payload);
            if (decoded is Map) {
              _open(Map<String, dynamic>.from(decoded));
            }
          } catch (_) {
            // 모임 알림 이외의 기존 payload는 모임 이동으로 처리하지 않습니다.
          }
        },
      );

      await _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(
            const AndroidNotificationChannel(
              'lightning_app_channel',
              '번개 모임 알림',
              importance: Importance.max,
            ),
          );
      if (!_active) return;

      // 포그라운드 표시를 로컬 알림 한 곳에서만 처리해 중복 표시를 방지합니다.
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
            alert: false,
            badge: false,
            sound: false,
          );
      if (!_active) return;

      _subscriptions.add(
        FirebaseMessaging.onMessage.listen((message) {
          unawaited(
            _show(message).catchError((Object error) {
              debugPrint('[알림 표시 실패] $error');
            }),
          );
        }),
      );
      _subscriptions.add(
        FirebaseMessaging.onMessageOpenedApp.listen(
          (message) => _open(message.data),
        ),
      );
      _subscriptions.add(
        FirebaseMessaging.instance.onTokenRefresh.listen((token) {
          unawaited(
            _saveToken(token).catchError((Object error) {
              debugPrint('[알림 토큰 저장 실패] $error');
            }),
          );
        }),
      );

      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) _open(initial.data);

      final localLaunch = await _local.getNotificationAppLaunchDetails();
      final payload = localLaunch?.notificationResponse?.payload;
      if (localLaunch?.didNotificationLaunchApp == true && payload != null) {
        try {
          _open(Map<String, dynamic>.from(jsonDecode(payload) as Map));
        } catch (_) {}
      }

      // 토큰 조회 실패가 수신 리스너 등록을 취소하지 않도록 마지막에 조회합니다.
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null) await _saveToken(token);
    } catch (error, stackTrace) {
      debugPrint('[알림 초기화 실패] $error');
      debugPrintStack(stackTrace: stackTrace);
    } finally {
      _initializing = false;
    }
  }

  Future<void> _saveToken(String token) async {
    if (!_active) return;
    _token = token;
    await FirebaseFirestore.instance.collection('users').doc(_uid).set({
      'fcmToken': token,
    }, SetOptions(merge: true));
    debugPrint('[알림 토큰 저장 완료] uid=$_uid');
  }

  void _open(Map<String, dynamic> data) {
    if (!_active) return;
    if (data['recipientUid'] != null && data['recipientUid'] != _uid) return;
    final type = data['type'];
    final id = type == 'chat_message' ? data['roomId'] : data['meetingId'];
    if (id is! String || id.isEmpty || id.contains('/')) return;

    if (type == 'chat_message') {
      onOpenChatRoom?.call(id);
    } else if (type == 'interest_meeting' ||
        type == 'meeting_reminder' ||
        type == 'meeting_join') {
      onOpenMeeting(id);
    }
  }

  Future<void> _show(RemoteMessage message) async {
    if (!_active || message.notification == null) return;
    if (message.data['recipientUid'] != null &&
        message.data['recipientUid'] != _uid) {
      return;
    }
    // 앱을 켜고 같은 채팅방을 보고 있을 때는 상단 푸시를 띄우지 않습니다.
    // 앱이 백그라운드/종료 상태이면 운영체제가 FCM 알림을 표시합니다.
    if (message.data['type'] == 'chat_message' &&
        message.data['roomId'] == _activeChatRoomId) {
      return;
    }

    final eventId = message.data['eventId']?.toString() ?? message.messageId;
    if (eventId != null && !_shown.add(eventId)) return;
    if (_shown.length > 200) _shown.remove(_shown.first);

    await _local.show(
      id: (eventId ?? message.hashCode.toString()).hashCode & 0x7fffffff,
      title: message.notification!.title,
      body: message.notification!.body,
      payload: jsonEncode(message.data),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'lightning_app_channel',
          '번개 모임 알림',
          importance: Importance.max,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      ),
    );
  }

  Future<void> dispose() {
    if (_disposed) return _previousCleanup;
    _disposed = true;
    _previousCleanup = _stop();
    return _previousCleanup;
  }

  Future<void> _stop() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();

    final uid = _uid;
    final token = _token;
    if (uid == null || token == null) return;

    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (error) {
      debugPrint('[알림 토큰 폐기 실패] $error');
    }

    try {
      final ref = FirebaseFirestore.instance.collection('users').doc(uid);
      // 로그아웃 전에 저장한 토큰과 같은 경우에만 제거합니다.
      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final snapshot = await transaction.get(ref);
        if (snapshot.data()?['fcmToken'] == token) {
          transaction.update(ref, {'fcmToken': FieldValue.delete()});
        }
      });
    } catch (error) {
      // 로그아웃/회원 탈퇴로 쓰기 권한이 사라진 경우에는 정리만 생략합니다.
      debugPrint('[알림 토큰 문서 정리 생략] $error');
    }
  }
}
