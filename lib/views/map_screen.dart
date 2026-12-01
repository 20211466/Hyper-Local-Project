import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'dart:convert';

import 'package:url_launcher/url_launcher.dart'; // 외부 지도(카카오/네이버) 실행용

import '../models/gathering_model.dart';
import '../services/chat_service.dart';
import '../services/geocoding_service.dart';
import '../widgets/meetup_card.dart';
import '../widgets/meeting_start_time_field.dart';
import 'gathering_detail_screen.dart';

import 'package:geocoding/geocoding.dart';
import '../screens/all_meetup_board.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => MapScreenState();
}

class MapScreenState extends State<MapScreen> {
  MapScreenState();

  late Stream<QuerySnapshot> _meetingsStream;
  late Stream<QuerySnapshot> _safeZonesStream;

  bool? _hasLocationPermission;

  GoogleMapController? mapController;
  Marker? _tempMarker;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  bool _isSheetOpen = false;
  LatLng? _currentP;
  double _currentHeading = 0.0;
  StreamSubscription<Position>? _positionStream;

  bool _isFirstLocationFetched = false;
  Timer? _debounce;
  BitmapDescriptor? _boltIcon;

  // 안심지킴이집 방패 마커 아이콘 저장 변수
  BitmapDescriptor? _safeZoneIcon;

  final Map<String, BitmapDescriptor> _categoryIcons = {};
  final Map<String, BitmapDescriptor> _urgentCategoryIcons = {};

  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _noteController = TextEditingController();
  String _selectedCategory = '기타';

  int _maxParticipants = 4;
  final List<String> _categories = ['운동', '식사', '공부', '게임', '산책', '기타'];

  bool _isAiLoading = false;
  String? _aiPolishFeedback;
  bool _aiPolishFeedbackIsError = false;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  LatLng _cameraCenter = const LatLng(37.9142, 127.1578);

  double _currentRadius = 1500.0;
  String _selectedTransport = '도보';

  final List<Map<String, dynamic>> _transportOptions = [
    {'label': '도보', 'icon': Icons.directions_walk, 'radius': 1500.0},
    {'label': '자전거', 'icon': Icons.directions_bike, 'radius': 3000.0},
    {'label': '대중교통', 'icon': Icons.directions_bus, 'radius': 5000.0},
    {'label': '자동차', 'icon': Icons.directions_car, 'radius': 8000.0},
  ];

  void openCreationSheet() {
    LatLng targetPos = _currentP ?? const LatLng(37.9142, 127.1578);
    _showInputSheet(targetPos);
  }

  @override
  void initState() {
    super.initState();

    _meetingsStream = _firestore.collection('meetings').snapshots();
    _safeZonesStream = _firestore.collection('safe_zones').snapshots();

    _loadBoltIcon();
    _loadAllCustomMarkers();
    _loadSafeZoneIcon();
    _checkPermissionAndFetchLocation();
  }

  @override
  void dispose() {
    _positionStream?.cancel();
    _titleController.dispose();
    _noteController.dispose();
    _searchController.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  // 안심지킴이집 전용 커스텀 마커(방패 모양) 생성 함수 (크기 축소 버전)
  Future<void> _loadSafeZoneIcon() async {
    final ui.PictureRecorder pictureRecorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(pictureRecorder);
    const double size = 50;

    final Offset center = const Offset(size / 2, size / 2);

    final bgPaint = Paint()..color = Colors.blueAccent;
    canvas.drawCircle(center, size / 2.5, bgPaint);

    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawCircle(center, size / 2.5, borderPaint);

    const IconData safeIcon = Icons.security;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    textPainter.text = TextSpan(
      text: String.fromCharCode(safeIcon.codePoint),
      style: TextStyle(
        fontSize: 22,
        fontFamily: safeIcon.fontFamily,
        package: safeIcon.fontPackage,
        color: Colors.white,
      ),
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset((size - textPainter.width) / 2, (size - textPainter.height) / 2),
    );

    final img = await pictureRecorder.endRecording().toImage(
      size.toInt(),
      size.toInt(),
    );
    final data = await img.toByteData(format: ui.ImageByteFormat.png);

    if (mounted) {
      setState(() {
        _safeZoneIcon = BitmapDescriptor.fromBytes(data!.buffer.asUint8List());
      });
    }
  }

  Future<BitmapDescriptor> _createCategoryMarker(
    String category,
    bool isUrgent,
  ) async {
    final ui.PictureRecorder pictureRecorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(pictureRecorder);

    const double size = 110;

    IconData categoryIcon = Icons.bolt;
    Color baseColor = Colors.green;

    switch (category) {
      case '운동':
        categoryIcon = Icons.directions_run;
        baseColor = Colors.blue;
        break;
      case '식사':
        categoryIcon = Icons.restaurant;
        baseColor = Colors.orange;
        break;
      case '공부':
        categoryIcon = Icons.menu_book;
        baseColor = Colors.purple;
        break;
      case '게임':
        categoryIcon = Icons.sports_esports;
        baseColor = Colors.indigo;
        break;
      case '산책':
        categoryIcon = Icons.pets;
        baseColor = Colors.teal;
        break;
      case '기타':
        categoryIcon = Icons.bolt;
        baseColor = Colors.green;
        break;
    }

    if (isUrgent) {
      baseColor = Colors.redAccent;
    }

    final double circleRadius = size / 3.5;
    final Offset circleCenter = const Offset(size / 2, size / 2 + 10);

    final shadowPaint = Paint()
      ..color = Colors.black26
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0);
    canvas.drawCircle(circleCenter, circleRadius, shadowPaint);

    final bgPaint = Paint()..color = Colors.white;
    canvas.drawCircle(circleCenter, circleRadius, bgPaint);

    final borderPaint = Paint()
      ..color = baseColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.0;
    canvas.drawCircle(circleCenter, circleRadius, borderPaint);

    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    textPainter.text = TextSpan(
      text: String.fromCharCode(categoryIcon.codePoint),
      style: TextStyle(
        fontSize: 28,
        fontFamily: categoryIcon.fontFamily,
        package: categoryIcon.fontPackage,
        color: baseColor,
      ),
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset(
        (size - textPainter.width) / 2,
        (size / 2 + 10) - textPainter.height / 2,
      ),
    );

    if (isUrgent) {
      final badgePaint = Paint()..color = Colors.redAccent;
      final Rect badgeRect = Rect.fromCenter(
        center: const Offset(size / 2, 18),
        width: 70,
        height: 26,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(badgeRect, const Radius.circular(12)),
        badgePaint,
      );

      final badgeText = TextPainter(textDirection: TextDirection.ltr);
      badgeText.text = const TextSpan(
        text: '마감 임박!',
        style: TextStyle(
          fontSize: 11,
          color: Colors.white,
          fontWeight: FontWeight.bold,
        ),
      );
      badgeText.layout();
      badgeText.paint(
        canvas,
        Offset((size - badgeText.width) / 2, 18 - badgeText.height / 2),
      );
    }

    final img = await pictureRecorder.endRecording().toImage(
      size.toInt(),
      size.toInt(),
    );
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.fromBytes(data!.buffer.asUint8List());
  }

  Future<void> _loadAllCustomMarkers() async {
    for (var cat in _categories) {
      _categoryIcons[cat] = await _createCategoryMarker(cat, false);
      _urgentCategoryIcons[cat] = await _createCategoryMarker(cat, true);
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadBoltIcon() async {
    try {
      final Uint8List markerIcon = await getBytesFromAsset(
        'assets/lightning_icon.png',
        50,
      );
      setState(() {
        _boltIcon = BitmapDescriptor.fromBytes(markerIcon);
      });
    } catch (e) {
      setState(() {
        _boltIcon = BitmapDescriptor.defaultMarkerWithHue(
          BitmapDescriptor.hueYellow,
        );
      });
    }
  }

  Future<Uint8List> getBytesFromAsset(String path, int width) async {
    ByteData data = await rootBundle.load(path);
    ui.Codec codec = await ui.instantiateImageCodec(
      data.buffer.asUint8List(),
      targetWidth: width,
    );
    ui.FrameInfo fi = await codec.getNextFrame();
    return (await fi.image.toByteData(
      format: ui.ImageByteFormat.png,
    ))!.buffer.asUint8List();
  }

  Future<void> _checkPermissionAndFetchLocation() async {
    bool serviceEnabled;
    LocationPermission permission;

    serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      setState(() => _hasLocationPermission = false);
      return;
    }

    permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        setState(() => _hasLocationPermission = false);
        return;
      }
    }

    if (permission == LocationPermission.deniedForever) {
      setState(() => _hasLocationPermission = false);
      return;
    }

    setState(() => _hasLocationPermission = true);

    _positionStream =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen((Position position) {
          if (mounted) {
            setState(() {
              _currentP = LatLng(position.latitude, position.longitude);
              _currentHeading = position.heading;

              if (!_isFirstLocationFetched && mapController != null) {
                _cameraCenter = _currentP!;
                mapController!.animateCamera(
                  CameraUpdate.newLatLngZoom(_currentP!, 13),
                );
                _isFirstLocationFetched = true;
              } else if (mapController == null) {
                _cameraCenter = _currentP!;
              }
            });
          }
        });
  }

  // 지도 앱 실행을 시도합니다.
  // Android 11 이상에서는 AndroidManifest.xml의 <queries>에
  // kakaomap, nmap 스킴을 등록해야 canLaunchUrl이 정상적으로 확인됩니다.
  Future<bool> _tryLaunchMapApp(Uri url, String appName) async {
    try {
      final bool canOpen = await canLaunchUrl(url);
      debugPrint('[SOS] $appName canLaunchUrl: $canOpen');

      if (!canOpen) return false;

      final bool launched = await launchUrl(
        url,
        mode: LaunchMode.externalApplication,
      );
      debugPrint('[SOS] $appName launchUrl: $launched');
      return launched;
    } catch (e) {
      debugPrint('[SOS] $appName 실행 실패: $e');
      return false;
    }
  }

  // 내 현재 위치에서 가장 가까운 대피소를 찾아 길안내 실행
  // 우선순위: 카카오맵 → 네이버 지도 → Google 지도
  Future<void> _findNearestSafeZoneAndLaunch() async {
    if (_currentP == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('현재 위치를 찾을 수 없습니다.')));
      return;
    }

    final LatLng start = _currentP!;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) =>
          const Center(child: CircularProgressIndicator(color: Colors.red)),
    );
    bool loadingDialogOpen = true;

    try {
      final QuerySnapshot safeZoneSnapshot = await _firestore
          .collection('safe_zones')
          .get();

      double minDistance = double.infinity;
      Map<String, dynamic>? closestZone;

      // GPS 위치와 가장 가까운 대피소를 찾습니다.
      for (final doc in safeZoneSnapshot.docs) {
        final data = doc.data() as Map<String, dynamic>;
        final double? lat = (data['lat'] as num?)?.toDouble();
        final double? lng = (data['lng'] as num?)?.toDouble();

        if (lat == null || lng == null || (lat == 0.0 && lng == 0.0)) {
          continue;
        }

        final double distance = Geolocator.distanceBetween(
          start.latitude,
          start.longitude,
          lat,
          lng,
        );

        if (distance < minDistance) {
          minDistance = distance;
          closestZone = data;
        }
      }

      if (!mounted) return;

      Navigator.of(context).pop();
      loadingDialogOpen = false;

      if (closestZone == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('가까운 안심지킴이집을 찾을 수 없습니다.')));
        return;
      }

      final double destLat = (closestZone['lat'] as num).toDouble();
      final double destLng = (closestZone['lng'] as num).toDouble();
      final String destName = (closestZone['name'] ?? '안심지킴이집').toString();

      debugPrint(
        '[SOS] 가장 가까운 대피소: $destName, '
        '거리: ${minDistance.toStringAsFixed(1)}m, '
        '좌표: $destLat,$destLng',
      );

      // 1순위: 카카오맵 도보 길찾기.
      final Uri kakaoMapUrl = Uri.parse(
        'kakaomap://route'
        '?sp=${start.latitude},${start.longitude}'
        '&ep=$destLat,$destLng'
        '&by=foot',
      );

      // 2순위: 네이버 지도 도보 길찾기.
      final Uri naverMapUrl = Uri.parse(
        'nmap://route/walk'
        '?slat=${start.latitude}'
        '&slng=${start.longitude}'
        '&sname=${Uri.encodeComponent('현재 위치')}'
        '&dlat=$destLat'
        '&dlng=$destLng'
        '&dname=${Uri.encodeComponent(destName)}'
        '&appname=com.example.hyper_local_project',
      );

      // 마지막 대체 경로: Google 지도 도보 길찾기.
      final Uri googleMapUrl = Uri.parse(
        'https://www.google.com/maps/dir/'
        '?api=1'
        '&origin=${start.latitude},${start.longitude}'
        '&destination=$destLat,$destLng'
        '&travelmode=walking',
      );

      // Chrome 등 웹에서는 앱 전용 URL Scheme을 실행하지 않습니다.
      if (kIsWeb) {
        final bool launched = await launchUrl(
          googleMapUrl,
          mode: LaunchMode.platformDefault,
        );
        if (!launched && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Google 지도 웹을 열 수 없습니다.')),
          );
        }
        return;
      }

      // 카카오맵 → 네이버 지도 순서로 실행하고, 둘 다 실행할 수 없을 때만 Google 지도를 엽니다.
      bool launched = await _tryLaunchMapApp(kakaoMapUrl, '카카오맵');

      if (!launched) {
        launched = await _tryLaunchMapApp(naverMapUrl, '네이버 지도');
      }

      if (!launched) {
        launched = await launchUrl(
          googleMapUrl,
          mode: LaunchMode.externalApplication,
        );
        debugPrint('[SOS] Google 지도 실행 결과: $launched');
      }

      if (!launched && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('길안내 앱을 실행할 수 없습니다.')));
      }
    } catch (e, stackTrace) {
      debugPrint('[SOS] 대피소 검색 또는 길안내 오류: $e');
      debugPrintStack(stackTrace: stackTrace);

      if (mounted) {
        if (loadingDialogOpen) {
          Navigator.of(context).pop();
          loadingDialogOpen = false;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('대피소 정보를 불러오거나 길안내를 실행할 수 없습니다.')),
        );
      }
    }
  }

  Future<void> _polishTextWithAI(StateSetter setSheetState) async {
    if (_isAiLoading) return;

    // BottomSheet가 닫힌 뒤 AI 응답이 도착해도 화면 갱신 오류가 발생하지 않도록 처리합니다.
    void updateSheet(VoidCallback callback) {
      if (!mounted) return;
      try {
        setSheetState(callback);
      } catch (error) {
        debugPrint('[AI 모집글] BottomSheet가 닫혀 화면 갱신을 건너뜁니다: $error');
      }
    }

    void showFeedback(String message, {required bool isError}) {
      updateSheet(() {
        _aiPolishFeedback = message;
        _aiPolishFeedbackIsError = isError;
        _isAiLoading = false;
      });

      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError
              ? Colors.red.shade700
              : Colors.green.shade700,
          duration: Duration(seconds: isError ? 6 : 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }

    // 제목 또는 상세 설명 중 하나만 입력해도 AI 작성을 진행할 수 있습니다.
    final inputTitle = _titleController.text.trim();
    final inputNote = _noteController.text.trim();

    if (inputTitle.isEmpty && inputNote.isEmpty) {
      showFeedback('모임 주제나 상세 설명을 하나 이상 입력해 주세요.', isError: true);
      return;
    }

    final apiKey = dotenv.env['GEMINI_API_KEY']?.trim() ?? '';
    if (apiKey.isEmpty) {
      showFeedback(
        'Gemini API 키를 찾을 수 없습니다. 프로젝트의 .env 파일에 GEMINI_API_KEY가 설정되어 있는지 확인해 주세요.',
        isError: true,
      );
      return;
    }

    updateSheet(() {
      _isAiLoading = true;
      _aiPolishFeedback = null;
      _aiPolishFeedbackIsError = false;
    });

    try {
      final model = GenerativeModel(
        model: 'gemini-3.5-flash-lite',
        apiKey: apiKey,
        generationConfig: GenerationConfig(
          responseMimeType: 'application/json',
          maxOutputTokens: 300,
          temperature: 0.45,
        ),
      );

      final prompt =
          '''
너는 동네 번개 모임의 모집글을 작성하는 도우미야.
사용자가 입력한 정보를 바탕으로 모임 제목과 상세 설명을 모두 작성해.

카테고리: $_selectedCategory
사용자가 입력한 제목 또는 주제: ${inputTitle.isEmpty ? '입력하지 않음' : inputTitle}
사용자가 입력한 추가 설명: ${inputNote.isEmpty ? '입력하지 않음' : inputNote}

작성 규칙:
1. 제목(title)은 모임 내용을 잘 나타내는 자연스러운 한국어 문장으로 작성하고 30자 이내로 작성해.
2. 상세 설명(description)은 처음 보는 사람도 모임 내용을 이해하고 참여 여부를 판단할 수 있도록 1~3문장, 120자 이내로 작성해.
3. 제목이 비어 있으면 상세 설명과 카테고리를 바탕으로 제목을 새로 만들어.
4. 상세 설명이 비어 있으면 제목과 카테고리를 바탕으로 부담 없는 소개 문장을 만들어.
5. 사용자가 제공하지 않은 날짜, 시간, 장소, 가격, 준비물 등의 사실을 임의로 만들지 마.
6. 입력된 정보의 의미를 유지하고, 과장하거나 사실을 추가하지 마.
7. 이모지, 마크다운, 인사말, JSON 바깥의 설명은 넣지 마.

반드시 다음 JSON 형식으로만 반환해:
{"title":"생성한 모임 제목","description":"생성한 상세 설명"}
''';

      final response = await model
          .generateContent([Content.text(prompt)])
          .timeout(const Duration(seconds: 20));

      var responseText = response.text?.trim() ?? '';
      if (responseText.isEmpty) {
        throw const FormatException(
          'AI가 빈 응답을 반환했습니다. 모임 주제나 설명을 조금 더 구체적으로 입력한 뒤 다시 시도해 주세요.',
        );
      }

      // JSON 앞뒤에 불필요한 문자가 포함된 경우에도 JSON 본문만 추출합니다.
      final jsonStart = responseText.indexOf('{');
      final jsonEnd = responseText.lastIndexOf('}');
      if (jsonStart < 0 || jsonEnd <= jsonStart) {
        throw const FormatException('AI 응답에서 제목과 상세 설명을 읽지 못했습니다. 다시 시도해 주세요.');
      }
      responseText = responseText.substring(jsonStart, jsonEnd + 1);

      final dynamic decoded;
      try {
        decoded = jsonDecode(responseText);
      } on FormatException {
        throw const FormatException('AI 응답 형식이 올바르지 않습니다. 다시 시도해 주세요.');
      }

      if (decoded is! Map) {
        throw const FormatException('AI 응답 형식이 올바르지 않습니다. 다시 시도해 주세요.');
      }

      final generatedTitle = (decoded['title'] ?? '').toString().trim();
      final generatedDescription = (decoded['description'] ?? '')
          .toString()
          .trim();

      if (generatedTitle.isEmpty || generatedDescription.isEmpty) {
        throw const FormatException(
          'AI가 제목 또는 상세 설명을 완성하지 못했습니다. 입력 내용을 보완한 뒤 다시 시도해 주세요.',
        );
      }

      // 두 결과를 각각 해당 입력란에 넣어 사용자가 다시 수정할 수 있게 합니다.
      updateSheet(() {
        _titleController.value = TextEditingValue(
          text: generatedTitle,
          selection: TextSelection.collapsed(offset: generatedTitle.length),
        );
        _noteController.value = TextEditingValue(
          text: generatedDescription,
          selection: TextSelection.collapsed(
            offset: generatedDescription.length,
          ),
        );
        _aiPolishFeedback =
            'AI가 모임 제목과 상세 설명을 모두 작성했습니다. 내용을 확인하고 자유롭게 수정해 주세요.';
        _aiPolishFeedbackIsError = false;
      });

      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('AI가 모임 제목과 상세 설명을 작성했습니다.'),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on TimeoutException {
      showFeedback(
        'AI 응답 시간이 초과되었습니다(20초). 인터넷 연결이나 API 사용량을 확인한 뒤 다시 시도해 주세요.',
        isError: true,
      );
    } catch (error, stackTrace) {
      debugPrint('[AI 모집글 작성 실패] $error');
      debugPrintStack(stackTrace: stackTrace);

      final raw = error.toString();
      final lower = raw.toLowerCase();
      String message;

      if (raw.contains('429') ||
          lower.contains('quota') ||
          lower.contains('resource_exhausted')) {
        message = 'Gemini API 사용량 한도에 도달했습니다. 잠시 기다린 후 다시 시도해 주세요.';
      } else if (raw.contains('403') ||
          raw.contains('401') ||
          lower.contains('api key not valid') ||
          lower.contains('permission_denied')) {
        message =
            'Gemini API 인증에 실패했습니다. .env의 GEMINI_API_KEY와 API 사용 권한을 확인해 주세요.';
      } else if (raw.contains('404') || lower.contains('not found')) {
        message = 'Gemini 모델을 찾을 수 없습니다. 모델 이름이나 API 지원 여부를 확인해 주세요.';
      } else if (lower.contains('socket') ||
          lower.contains('network') ||
          lower.contains('failed host lookup') ||
          lower.contains('clientexception') ||
          lower.contains('xmlhttprequest')) {
        message = '네트워크 연결 또는 브라우저 요청이 실패했습니다. 인터넷 연결을 확인하고 다시 시도해 주세요.';
      } else if (error is FormatException) {
        message = error.message;
      } else {
        final detail = raw.length > 180 ? '${raw.substring(0, 180)}…' : raw;
        message = 'AI 모집글 작성에 실패했습니다. 다시 시도해 주세요.\n오류 내용: $detail';
      }

      showFeedback(message, isError: true);
    } finally {
      updateSheet(() => _isAiLoading = false);
    }
  }

  void _executeSearch(String query) {
    setState(() => _searchQuery = query);
    Navigator.pop(context);

    if (query.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            "🔍 '$query' 검색 결과를 지도에 표시합니다.",
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _showSearchDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          '번개 모임 검색',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        content: TextField(
          controller: _searchController,
          autofocus: true,
          decoration: InputDecoration(
            hintText: '검색할 키워드 (예: 피시방, 식사 등)',
            filled: true,
            fillColor: Colors.grey[100],
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            prefixIcon: const Icon(Icons.search, color: Colors.green),
          ),
          onSubmitted: (value) => _executeSearch(value.trim()),
        ),
        actions: [
          if (_searchQuery.isNotEmpty)
            TextButton(
              onPressed: () {
                setState(() {
                  _searchQuery = '';
                  _searchController.clear();
                });
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text("검색 필터를 해제했습니다."),
                    duration: Duration(seconds: 1),
                  ),
                );
              },
              child: const Text('검색 초기화', style: TextStyle(color: Colors.red)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('취소', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
            ),
            onPressed: () => _executeSearch(_searchController.text.trim()),
            child: const Text('검색'),
          ),
        ],
      ),
    );
  }

  // 동/읍/면 이름을 입력하면 그 위치로 지도 카메라를 이동시킵니다.
  Future<void> _openLocationSearch() async {
    final result = await showDialog<LatLng>(
      context: context,
      builder: (context) =>
          _LocationSearchDialog(onSearch: GeocodingService.searchPlace),
    );

    if (result == null || !mounted) return;

    setState(() => _cameraCenter = result);
    mapController?.animateCamera(CameraUpdate.newLatLngZoom(result, 15));

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('📍 해당 위치로 이동했어요. 주변 번개 모임을 확인해보세요!'),
        backgroundColor: Colors.green,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 2),
      ),
    );
  }

  void _showListBottomSheet(List<QueryDocumentSnapshot> filteredDocs) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return DraggableScrollableSheet(
          initialChildSize: 0.6,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          builder: (_, controller) {
            return Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 40,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.grey[300],
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _searchQuery.isEmpty
                              ? "내 주변 번개 모임"
                              : "'$_searchQuery' 검색 결과",
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          "총 ${filteredDocs.length}건",
                          style: const TextStyle(
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: filteredDocs.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(20),
                                  decoration: BoxDecoration(
                                    color: Colors.green[50],
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.bolt_rounded,
                                    size: 50,
                                    color: Colors.green,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                const Text(
                                  "주변에 진행 중인 번개가 없어요!",
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black87,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                const Text(
                                  "지도를 길게 눌러 첫 번째 번개를 만들어보세요.",
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Colors.grey,
                                  ),
                                ),
                                const SizedBox(height: 20),
                                ElevatedButton(
                                  onPressed: () {
                                    Navigator.pop(context);
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.green,
                                    foregroundColor: Colors.white,
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 20,
                                      vertical: 10,
                                    ),
                                  ),
                                  child: const Text(
                                    "지도에서 직접 만들기",
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : ListView.builder(
                            controller: controller,
                            padding: const EdgeInsets.all(16),
                            itemCount: filteredDocs.length,
                            itemBuilder: (context, index) {
                              final data =
                                  filteredDocs[index].data()
                                      as Map<String, dynamic>;

                              final gathering = Gathering(
                                title: data['title'] ?? '제목 없음',
                                location: data['location'] ?? "지도 표시 지점",
                                date: data['time'] ?? '시간 미정',
                                description:
                                    data['description'] ?? "지도에서 등록된 번개 모임입니다.",
                              );

                              return GestureDetector(
                                onTap: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (context) =>
                                          GatheringDetailScreen(
                                            gathering: gathering,
                                            meetupData: data,
                                            meetingId: filteredDocs[index].id,
                                          ),
                                    ),
                                  );
                                },
                                child: MeetupCard(meetupData: data),
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Gathering _buildGatheringFromData(Map<String, dynamic> data) {
    return Gathering(
      title: (data['title'] ?? '제목 없음').toString(),
      location: (data['dong'] ?? data['region'] ?? '지도 표시 지점').toString(),
      date: (data['time'] ?? '시간 미정').toString(),
      description: (data['description'] ?? '상세 설명이 없습니다.').toString(),
    );
  }

  void _openMeetingDetails(String meetingId, Map<String, dynamic> data) {
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GatheringDetailScreen(
          gathering: _buildGatheringFromData(data),
          meetupData: data,
          meetingId: meetingId,
        ),
      ),
    );
  }

  DateTime? _readMeetingDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  String _formatMeetingDateTime(DateTime value, BuildContext context) {
    final now = DateTime.now();
    final isToday =
        value.year == now.year &&
        value.month == now.month &&
        value.day == now.day;
    final dateText = isToday ? '오늘' : '${value.month}월 ${value.day}일';
    return '$dateText ${TimeOfDay.fromDateTime(value).format(context)}';
  }

  String _formatCreatedAt(DateTime? createdAt, BuildContext context) {
    if (createdAt == null) return '등록 시간 정보 없음';

    final difference = DateTime.now().difference(createdAt);
    String relativeText;
    if (difference.isNegative || difference.inSeconds < 60) {
      relativeText = '방금 전';
    } else if (difference.inMinutes < 60) {
      relativeText = '${difference.inMinutes}분 전';
    } else if (difference.inHours < 24) {
      relativeText = '${difference.inHours}시간 전';
    } else {
      relativeText = '${difference.inDays}일 전';
    }

    return '${_formatMeetingDateTime(createdAt, context)} · $relativeText';
  }

  // 모임 시간 설정 오류를 별도 다이얼로그로 안내합니다.
  // BottomSheet 위에 표시되므로 SnackBar가 가려지는 문제를 피할 수 있습니다.
  Future<void> _showTimeValidationDialog(String message) async {
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.access_time_filled, color: Colors.deepOrange),
            SizedBox(width: 8),
            Expanded(
              child: Text('시간 설정을 확인해주세요', style: TextStyle(fontSize: 18)),
            ),
          ],
        ),
        content: Text(
          message,
          style: const TextStyle(fontSize: 15, height: 1.5),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text('확인'),
          ),
        ],
      ),
    );
  }

  Future<void> _onMarkerTapped(String docId, Map<String, dynamic> data) async {
    if (_isSheetOpen) return;
    setState(() => _isSheetOpen = true);

    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (sheetContext) {
        bool isJoining = false;
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final user = FirebaseAuth.instance.currentUser;
            final uid = user?.uid;
            final participants = data['participants'] is List
                ? List<dynamic>.from(data['participants'] as List)
                : <dynamic>[];
            final creatorId = (data['creatorId'] ?? '').toString();
            final isAlreadyJoined =
                uid != null && (participants.contains(uid) || creatorId == uid);
            final current =
                (data['currentParticipants'] as num?)?.toInt() ??
                participants.length;
            final max = (data['maxParticipants'] as num?)?.toInt() ?? 4;
            final title = (data['title'] ?? '제목 없음').toString();
            final category = (data['category'] ?? '기타').toString();
            final now = DateTime.now();
            final createdAt = _readMeetingDate(data['createdAt']);
            final startsAt = _readMeetingDate(data['startsAt']);
            final deadlineAt = _readMeetingDate(data['deadline']);
            final isMeetingStarted = startsAt != null && !startsAt.isAfter(now);
            final isRecruitmentClosed =
                deadlineAt != null && !deadlineAt.isAfter(now);
            final isRecruitmentFull = current >= max;
            final statusText = isMeetingStarted
                ? '모임 시작'
                : isRecruitmentClosed
                ? '모집 마감'
                : isRecruitmentFull
                ? '모집 완료'
                : '모집 중';
            final statusColor = isMeetingStarted || isRecruitmentClosed
                ? Colors.grey
                : isRecruitmentFull
                ? Colors.orange
                : Colors.green;
            final canJoin =
                !isMeetingStarted && !isRecruitmentClosed && !isRecruitmentFull;
            final startTimeText = startsAt != null
                ? _formatMeetingDateTime(startsAt, sheetContext)
                : (data['time'] ?? '시간 미정').toString();
            final deadlineTimeText = deadlineAt != null
                ? _formatMeetingDateTime(deadlineAt, sheetContext)
                : (data['deadlineTime'] ?? '마감 시간 정보 없음').toString();

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.only(
                  top: 12,
                  left: 24,
                  right: 24,
                  bottom: 24,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 5,
                        decoration: BoxDecoration(
                          color: Colors.grey[300],
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.green[50],
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        category,
                        style: const TextStyle(
                          color: Colors.green,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      (data['description'] ?? '상세 설명이 없습니다.').toString(),
                      style: const TextStyle(
                        fontSize: 16,
                        color: Colors.black54,
                        height: 1.4,
                      ),
                    ),
                    const Divider(height: 40, thickness: 1),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(
                              Icons.people_outline,
                              color: Colors.grey,
                              size: 20,
                            ),
                            SizedBox(width: 6),
                            Text(
                              '참여 인원',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          '$current / $max 명',
                          style: TextStyle(
                            color: current >= max ? Colors.red : Colors.green,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: LinearProgressIndicator(
                        value: max <= 0 ? 0 : (current / max).clamp(0.0, 1.0),
                        backgroundColor: Colors.grey[100],
                        color: current >= max ? Colors.redAccent : Colors.green,
                        minHeight: 12,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.grey.shade200),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Text(
                                '모임 시간 안내',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87,
                                ),
                              ),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: statusColor.withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  statusText,
                                  style: TextStyle(
                                    color: statusColor,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 13),
                          Row(
                            children: [
                              Icon(
                                Icons.edit_calendar_outlined,
                                size: 17,
                                color: Colors.grey.shade600,
                              ),
                              const SizedBox(width: 8),
                              const SizedBox(
                                width: 94,
                                child: Text(
                                  '등록 시간',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.black54,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  _formatCreatedAt(createdAt, sheetContext),
                                  textAlign: TextAlign.end,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Colors.black87,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 11),
                          Row(
                            children: [
                              const Icon(
                                Icons.event_busy,
                                size: 18,
                                color: Colors.deepOrange,
                              ),
                              const SizedBox(width: 8),
                              const SizedBox(
                                width: 94,
                                child: Text(
                                  '모집 마감',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.black54,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  deadlineTimeText,
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: isRecruitmentClosed
                                        ? Colors.grey.shade600
                                        : Colors.deepOrange.shade700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 11),
                          Row(
                            children: [
                              const Icon(
                                Icons.schedule,
                                size: 18,
                                color: Colors.green,
                              ),
                              const SizedBox(width: 8),
                              const SizedBox(
                                width: 94,
                                child: Text(
                                  '모임 시작',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.black54,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  startTimeText,
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                    color: isMeetingStarted
                                        ? Colors.grey.shade600
                                        : Colors.green.shade700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 11),
                          const Divider(height: 1),
                          const SizedBox(height: 9),
                          Text(
                            isMeetingStarted
                                ? '모임 시작 시간이 지났어요.'
                                : isRecruitmentClosed
                                ? '모집이 마감되어 더 이상 참여 신청할 수 없어요.'
                                : isRecruitmentFull
                                ? '참여 인원이 모두 모였어요.'
                                : '모집 마감 시간 전까지 참여 신청할 수 있어요.',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.black54,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 25),
                    SizedBox(
                      width: double.infinity,
                      height: 55,
                      child: ElevatedButton(
                        onPressed: isJoining
                            ? null
                            : isAlreadyJoined
                            ? () => Navigator.pop(sheetContext, 'open_detail')
                            : !canJoin
                            ? null
                            : () async {
                                final joiningUser =
                                    FirebaseAuth.instance.currentUser;
                                if (joiningUser == null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('로그인 후 모임에 참여할 수 있습니다.'),
                                    ),
                                  );
                                  return;
                                }

                                setSheetState(() => isJoining = true);
                                try {
                                  final myDoc = await _firestore
                                      .collection('users')
                                      .doc(joiningUser.uid)
                                      .get();
                                  final myData =
                                      myDoc.data() ?? <String, dynamic>{};
                                  final myMbti = (myData['mbti'] ?? 'ENFP')
                                      .toString();

                                  var creatorMbti = 'ISTJ';
                                  if (creatorId.isNotEmpty) {
                                    final creatorDoc = await _firestore
                                        .collection('users')
                                        .doc(creatorId)
                                        .get();
                                    creatorMbti =
                                        (creatorDoc.data()?['mbti'] ?? 'ISTJ')
                                            .toString();
                                  }

                                  final isExtremeMatch =
                                      (myMbti.startsWith('E') &&
                                          creatorMbti.startsWith('I')) ||
                                      (myMbti.startsWith('I') &&
                                          creatorMbti.startsWith('E'));

                                  if (isExtremeMatch) {
                                    final proceed = await showDialog<bool>(
                                      context: sheetContext,
                                      builder: (dialogContext) => AlertDialog(
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            20,
                                          ),
                                        ),
                                        title: const Text(
                                          '🚨 앗, 잠깐만요!',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        content: Text(
                                          '방장님은 [$creatorMbti]이고\n회원님은 [$myMbti]네요!\n\n'
                                          '텐션이 다를 수도 있는데, 그래도 참여하시겠어요? 😆',
                                          style: const TextStyle(
                                            fontSize: 16,
                                            height: 1.4,
                                          ),
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () => Navigator.pop(
                                              dialogContext,
                                              false,
                                            ),
                                            child: const Text('다음에 할게요 💦'),
                                          ),
                                          ElevatedButton(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: Colors.green,
                                              foregroundColor: Colors.white,
                                            ),
                                            onPressed: () => Navigator.pop(
                                              dialogContext,
                                              true,
                                            ),
                                            child: const Text('도전할게요! 🔥'),
                                          ),
                                        ],
                                      ),
                                    );

                                    if (!sheetContext.mounted) return;
                                    if (proceed != true) {
                                      setSheetState(() => isJoining = false);
                                      return;
                                    }
                                  }

                                  final meetingRef = _firestore
                                      .collection('meetings')
                                      .doc(docId);
                                  final joinStatus = await _firestore
                                      .runTransaction<String>((
                                        transaction,
                                      ) async {
                                        final meetingSnapshot =
                                            await transaction.get(meetingRef);
                                        if (!meetingSnapshot.exists) {
                                          return 'missing';
                                        }

                                        final latestData =
                                            meetingSnapshot.data() ??
                                            <String, dynamic>{};
                                        final latestParticipants =
                                            latestData['participants'] is List
                                            ? List<dynamic>.from(
                                                latestData['participants']
                                                    as List,
                                              )
                                            : <dynamic>[];

                                        // 방장에게 강퇴당한 사용자는 다시 참여할 수 없습니다.
                                        final kicked =
                                            latestData['kickedUsers'];
                                        if (kicked is List &&
                                            kicked.contains(joiningUser.uid)) {
                                          return 'kicked';
                                        }

                                        // 이미 참여했거나 모임 방장인 경우
                                        if (latestData['creatorId'] ==
                                                joiningUser.uid ||
                                            latestParticipants.contains(
                                              joiningUser.uid,
                                            )) {
                                          return 'already_joined';
                                        }

                                        final now = DateTime.now();
                                        final deadline = _readMeetingDate(
                                          latestData['deadline'],
                                        );
                                        final expireAt = _readMeetingDate(
                                          latestData['expireAt'],
                                        );
                                        if ((deadline != null &&
                                                !deadline.isAfter(now)) ||
                                            (expireAt != null &&
                                                !expireAt.isAfter(now))) {
                                          return 'expired';
                                        }

                                        final latestCount =
                                            (latestData['currentParticipants']
                                                    as num?)
                                                ?.toInt() ??
                                            latestParticipants.length;
                                        final latestMax =
                                            (latestData['maxParticipants']
                                                    as num?)
                                                ?.toInt() ??
                                            4;
                                        if (latestCount >= latestMax) {
                                          return 'full';
                                        }

                                        transaction.update(meetingRef, {
                                          'participants': <dynamic>[
                                            ...latestParticipants,
                                            joiningUser.uid,
                                          ],
                                          'currentParticipants':
                                              latestCount + 1,
                                        });
                                        return 'joined';
                                      });

                                  if (!sheetContext.mounted) return;

                                  if (joinStatus == 'full' ||
                                      joinStatus == 'expired' ||
                                      joinStatus == 'missing' ||
                                      joinStatus == 'kicked') {
                                    final message = switch (joinStatus) {
                                      'full' => '모임 정원이 모두 찼습니다.',
                                      'expired' => '모임 마감 시간이 지나 참여할 수 없습니다.',
                                      'kicked' =>
                                        '방장에 의해 내보내진 모임에는 다시 참여할 수 없습니다.',
                                      _ => '이미 삭제된 모임입니다.',
                                    };
                                    setSheetState(() => isJoining = false);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(message),
                                        backgroundColor: Colors.orange,
                                      ),
                                    );
                                    return;
                                  }

                                  final latestSnapshot = await meetingRef.get();
                                  final latestMeetingData =
                                      latestSnapshot.data() ?? data;
                                  var chatConnected = true;
                                  try {
                                    await ChatService().joinRoom(
                                      meetingId: docId,
                                      meetingData: latestMeetingData,
                                    );
                                  } catch (chatError) {
                                    chatConnected = false;
                                    debugPrint(
                                      '[지도 모임 참가 - 채팅방 연결 실패] $chatError',
                                    );
                                  }

                                  if (joinStatus == 'joined') {
                                    try {
                                      await _firestore
                                          .collection('users')
                                          .doc(joiningUser.uid)
                                          .set({
                                            'meetingCount':
                                                FieldValue.increment(1),
                                          }, SetOptions(merge: true));
                                    } catch (profileError) {
                                      debugPrint(
                                        '[모임 참가 횟수 갱신 실패] $profileError',
                                      );
                                    }
                                  }

                                  if (!sheetContext.mounted) return;
                                  final sheetResult = !chatConnected
                                      ? 'joined_chat_error'
                                      : (joinStatus == 'already_joined'
                                            ? 'already_joined'
                                            : 'joined');
                                  Navigator.pop(sheetContext, sheetResult);
                                } catch (e) {
                                  if (sheetContext.mounted) {
                                    setSheetState(() => isJoining = false);
                                  }
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('모임 참가에 실패했습니다: $e'),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                }
                              },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: isAlreadyJoined
                              ? Colors.green
                              : (canJoin
                                    ? Colors.amber[400]
                                    : Colors.grey[300]),
                          foregroundColor: isAlreadyJoined || canJoin
                              ? Colors.white
                              : Colors.black87,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15),
                          ),
                        ),
                        child: isJoining
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                              )
                            : Text(
                                isAlreadyJoined
                                    ? '모임 상세 및 길안내'
                                    : canJoin
                                    ? '⚡ 이 번개 참여하기'
                                    : statusText,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                      ),
                    ),
                    if (isAlreadyJoined) ...[
                      const SizedBox(height: 9),
                      const Center(
                        child: Text(
                          '이미 참여한 모임입니다. 상세 화면에서 도보·자전거 길안내를 이용할 수 있어요.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: Colors.black54),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    if (!mounted) return;
    setState(() => _isSheetOpen = false);

    if (result == 'open_detail') {
      _openMeetingDetails(docId, data);
    } else if (result == 'joined' ||
        result == 'joined_chat_error' ||
        result == 'already_joined') {
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 5),
          backgroundColor: result == 'joined'
              ? Colors.green.shade700
              : Colors.orange.shade800,
          content: Text(
            result == 'joined'
                ? '🎉 모임 참가에 성공했습니다! 채팅과 길안내를 이용할 수 있어요.'
                : result == 'already_joined'
                ? '이미 참가한 모임입니다. 상세 화면에서 길안내를 이용하세요.'
                : '🎉 모임 참가에는 성공했지만 채팅방 연결에 실패했습니다. 채팅 탭에서 다시 확인해 주세요.',
          ),
          action: SnackBarAction(
            label: '상세·길안내',
            textColor: Colors.white,
            onPressed: () => _openMeetingDetails(docId, data),
          ),
        ),
      );
    }
  }

  // 인근 안심지킴이집(100m 이내) 확인 함수
  Future<Map<String, dynamic>> _checkNearestSafeZone(
    double meetupLat,
    double meetupLng,
  ) async {
    try {
      QuerySnapshot safeZoneSnapshot = await FirebaseFirestore.instance
          .collection('safe_zones')
          .get();

      for (var doc in safeZoneSnapshot.docs) {
        final data = doc.data() as Map<String, dynamic>;
        double zoneLat = data['lat'] ?? 0.0;
        double zoneLng = data['lng'] ?? 0.0;
        String storeName = data['name'] ?? '안심지킴이집';

        double distanceInMeters = Geolocator.distanceBetween(
          meetupLat,
          meetupLng,
          zoneLat,
          zoneLng,
        );

        if (distanceInMeters <= 100.0) {
          return {
            'isSafe': true,
            'storeName': storeName,
            'distance': distanceInMeters.toInt(),
          };
        }
      }
    } catch (e) {
      print("안심지킴이집 확인 중 에러: $e");
    }
    return {'isSafe': false, 'storeName': '', 'distance': 0};
  }

  void _showInputSheet(LatLng pos) async {
    if (_isSheetOpen) return;
    DateTime? startsAt;
    DateTime? deadlineAt;
    _aiPolishFeedback = null;
    _aiPolishFeedbackIsError = false;
    setState(() => _isSheetOpen = true);
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.85,
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
            top: 24,
            left: 24,
            right: 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Center(
                  child: Text(
                    '⚡ 새로운 번개 만들기',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  '어떤 모임인가요?',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: Colors.grey,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8.0,
                  children: _categories.map((category) {
                    return ChoiceChip(
                      label: Text(category),
                      selected: _selectedCategory == category,
                      selectedColor: Colors.green[200],
                      onSelected: (bool selected) {
                        setSheetState(() {
                          if (selected && _selectedCategory != category) {
                            _selectedCategory = category;
                            _titleController.clear();
                            _noteController.clear();
                            _maxParticipants = 4;
                          }
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 15),
                TextField(
                  controller: _titleController,
                  decoration: const InputDecoration(
                    labelText: '모임 주제 또는 핵심 키워드 (선택)',
                    hintText: '예: 주말 공원 산책, 보드게임 모임',
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    onPressed: _isAiLoading
                        ? null
                        : () => _polishTextWithAI(setSheetState),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.purple,
                      side: const BorderSide(color: Colors.purple, width: 1.2),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    icon: _isAiLoading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.purple,
                            ),
                          )
                        : const Icon(Icons.auto_awesome, size: 16),
                    label: Text(
                      _isAiLoading ? 'AI 작성 중...' : 'AI 모집글 작성 🪄',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
                if (_aiPolishFeedback != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: _aiPolishFeedbackIsError
                          ? Colors.red.shade50
                          : Colors.green.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _aiPolishFeedbackIsError
                            ? Colors.red.shade200
                            : Colors.green.shade200,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          _aiPolishFeedbackIsError
                              ? Icons.error_outline
                              : Icons.check_circle_outline,
                          size: 19,
                          color: _aiPolishFeedbackIsError
                              ? Colors.red.shade700
                              : Colors.green.shade700,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _aiPolishFeedback!,
                            style: TextStyle(
                              color: _aiPolishFeedbackIsError
                                  ? Colors.red.shade900
                                  : Colors.green.shade900,
                              fontSize: 12,
                              height: 1.35,
                            ),
                          ),
                        ),
                        if (_aiPolishFeedbackIsError) ...[
                          const SizedBox(width: 4),
                          TextButton(
                            onPressed: _isAiLoading
                                ? null
                                : () => _polishTextWithAI(setSheetState),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('다시 시도'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                TextField(
                  controller: _noteController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '상세 설명',
                    hintText: '선택 사항이에요. 모임 주제만 입력해도 AI가 작성합니다.',
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      "최대 참여 인원: $_maxParticipants 명",
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Row(
                      children: [
                        IconButton(
                          onPressed: () => setSheetState(() {
                            if (_maxParticipants > 2) _maxParticipants--;
                          }),
                          icon: const Icon(
                            Icons.remove_circle_outline,
                            color: Colors.red,
                          ),
                        ),
                        IconButton(
                          onPressed: () => setSheetState(() {
                            if (_maxParticipants < 20) _maxParticipants++;
                          }),
                          icon: const Icon(
                            Icons.add_circle_outline,
                            color: Colors.green,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                MeetingStartTimeField(
                  title: '모임 시작 시간',
                  emptyText: '시작 시간 선택하기',
                  description: '오늘 이 시간에 모임을 시작해요.',
                  pickerHelpText: '오늘 모임이 시작될 시간을 선택해주세요',
                  selectedSuffix: '시작',
                  accentColor: Colors.green,
                  icon: Icons.schedule,
                  onChanged: (value) {
                    startsAt = value;
                  },
                ),
                const SizedBox(height: 10),
                MeetingStartTimeField(
                  title: '모임 마감 시간',
                  emptyText: '마감 시간 선택하기',
                  description: '이 시간까지 다른 사용자가 참여 신청을 할 수 있어요.',
                  pickerHelpText: '오늘 모임 참여 신청을 마감할 시간을 선택해주세요',
                  selectedSuffix: '마감',
                  accentColor: Colors.deepOrange,
                  icon: Icons.event_busy,
                  onChanged: (value) {
                    deadlineAt = value;
                  },
                ),
                const SizedBox(height: 8),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '날짜는 오늘로 자동 설정돼요. 마감 시간은 시작 시간보다 먼저여야 해요. 알림은 시작 시간을 기준으로 발송해요.',
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.black54,
                      height: 1.4,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton(
                    onPressed: () async {
                      final title = _titleController.text.trim();
                      if (title.isEmpty) {
                        ScaffoldMessenger.of(sheetContext).showSnackBar(
                          const SnackBar(
                            content: Text('모임 제목을 입력해주세요.'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                        return;
                      }

                      final start = startsAt;
                      if (start == null) {
                        ScaffoldMessenger.of(sheetContext).showSnackBar(
                          const SnackBar(
                            content: Text('모임 시작 시간을 선택해주세요.'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                        return;
                      }

                      final deadline = deadlineAt;
                      if (deadline == null) {
                        ScaffoldMessenger.of(sheetContext).showSnackBar(
                          const SnackBar(
                            content: Text('모임 마감 시간을 선택해주세요.'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                        return;
                      }

                      final validationNow = DateTime.now();
                      final minimumAllowedTime = validationNow.add(
                        const Duration(minutes: 2),
                      );
                      if (!start.isAfter(minimumAllowedTime)) {
                        ScaffoldMessenger.of(sheetContext).showSnackBar(
                          const SnackBar(
                            content: Text('모임 시작은 현재보다 2분 이상 뒤로 선택해주세요.'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                        return;
                      }

                      if (!deadline.isAfter(minimumAllowedTime)) {
                        ScaffoldMessenger.of(sheetContext).showSnackBar(
                          const SnackBar(
                            content: Text('모임 마감 시간은 현재보다 2분 이상 뒤로 선택해주세요.'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                        return;
                      }

                      // 마감 시간은 시작 시간보다 반드시 빨라야 합니다.
                      if (!deadline.isBefore(start)) {
                        await _showTimeValidationDialog(
                          '모임 마감 시간은 모임 시작 시간보다 먼저여야 해요.\n\n'
                          '예를 들어 모임 시작이 오후 9시라면 모집 마감은 오후 8시처럼 더 빠른 시간으로 설정해주세요.',
                        );
                        return;
                      }

                      showDialog(
                        context: sheetContext,
                        barrierDismissible: false,
                        builder: (dialogContext) =>
                            const Center(child: CircularProgressIndicator()),
                      );

                      try {
                        String savedRegion = '전체';
                        String savedDong = '동네 미상';

                        // 주소 변환(Geocoding) 실패 시 앱이 터지지 않도록 예외 처리
                        try {
                          List<Placemark> placemarks =
                              await placemarkFromCoordinates(
                                pos.latitude,
                                pos.longitude,
                              );
                          if (placemarks.isNotEmpty) {
                            final Placemark place = placemarks[0];
                            final String adminArea =
                                place.administrativeArea ?? '';
                            final String regionText =
                                [
                                      place.administrativeArea,
                                      place.subAdministrativeArea,
                                      place.locality,
                                      place.subLocality,
                                    ]
                                    .where(
                                      (value) =>
                                          value != null &&
                                          value.trim().isNotEmpty,
                                    )
                                    .join(' ')
                                    .toLowerCase()
                                    .replaceAll(RegExp(r'\s+'), '');

                            if (regionText.contains('서울') ||
                                regionText.contains('seoul')) {
                              savedRegion = '서울';
                            } else if (regionText.contains('인천') ||
                                regionText.contains('incheon')) {
                              savedRegion = '인천';
                            } else if (regionText.contains('경기') ||
                                regionText.contains('gyeonggi') ||
                                regionText.contains('남양주') ||
                                regionText.contains('namyangju') ||
                                regionText.contains('가평') ||
                                regionText.contains('고양') ||
                                regionText.contains('수원') ||
                                regionText.contains('성남') ||
                                regionText.contains('의정부') ||
                                regionText.contains('파주') ||
                                regionText.contains('용인') ||
                                regionText.contains('하남') ||
                                regionText.contains('구리') ||
                                regionText.contains('김포') ||
                                regionText.contains('화성') ||
                                regionText.contains('평택')) {
                              savedRegion = '경기';
                            } else if (regionText.contains('강원') ||
                                regionText.contains('gangwon')) {
                              savedRegion = '강원';
                            } else if (regionText.contains('충청') ||
                                regionText.contains('충북') ||
                                regionText.contains('충남') ||
                                regionText.contains('대전') ||
                                regionText.contains('세종') ||
                                regionText.contains('chungcheong')) {
                              savedRegion = '충청';
                            } else if (regionText.contains('전라') ||
                                regionText.contains('전북') ||
                                regionText.contains('전남') ||
                                regionText.contains('광주광역시') ||
                                regionText.contains('jeolla')) {
                              savedRegion = '전라';
                            } else if (regionText.contains('경상') ||
                                regionText.contains('경북') ||
                                regionText.contains('경남') ||
                                regionText.contains('부산') ||
                                regionText.contains('대구') ||
                                regionText.contains('울산') ||
                                regionText.contains('gyeongsang')) {
                              savedRegion = '경상';
                            } else if (regionText.contains('제주') ||
                                regionText.contains('jeju')) {
                              savedRegion = '제주';
                            } else {
                              savedRegion = adminArea.trim().isEmpty
                                  ? '전체'
                                  : adminArea.trim();
                            }

                            final dongCandidates = [
                              place.subLocality,
                              place.locality,
                              place.subAdministrativeArea,
                              place.thoroughfare,
                            ];
                            savedDong = dongCandidates
                                .where(
                                  (value) =>
                                      value != null && value.trim().isNotEmpty,
                                )
                                .map((value) => value!.trim())
                                .firstWhere(
                                  (value) => value.isNotEmpty,
                                  orElse: () => '동네 미상',
                                );
                          }
                        } catch (geoError) {
                          print("주소 변환 실패(기본값 사용): $geoError");
                        }

                        // 안심지킴이집 거리 검사 수행
                        Map<String, dynamic> safeCheck =
                            await _checkNearestSafeZone(
                              pos.latitude,
                              pos.longitude,
                            );

                        // 주소 변환과 안전 구역 확인 중 시간이 지나지 않았는지 다시 확인합니다.
                        final saveValidationNow = DateTime.now();
                        if (!start.isAfter(saveValidationNow) ||
                            !deadline.isAfter(saveValidationNow)) {
                          Navigator.of(sheetContext).pop(); // 로딩 닫기
                          ScaffoldMessenger.of(sheetContext).showSnackBar(
                            const SnackBar(
                              content: Text(
                                '선택한 시작 시간 또는 마감 시간이 지났어요. 시간을 다시 선택해주세요.',
                              ),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                          return;
                        }

                        if (!deadline.isBefore(start)) {
                          Navigator.of(sheetContext).pop(); // 로딩 닫기
                          await _showTimeValidationDialog(
                            '모임 마감 시간은 모임 시작 시간보다 먼저여야 해요.\n\n'
                            '모임 시작 시간보다 더 빠른 시간으로 다시 설정해주세요.',
                          );
                          return;
                        }

                        // 날짜 입력은 제공하지 않고, 시작/마감 모두 오늘 날짜 + 선택한 시간으로 저장합니다.
                        // 참여 신청은 마감 시간까지만 가능하며, 알림 기준은 startsAt(모임 시작 시간)입니다.
                        final expireTime = start.add(const Duration(days: 3));
                        final user = FirebaseAuth.instance.currentUser;

                        final meetingData = {
                          'title': title,
                          'category': _selectedCategory,
                          'description': _noteController.text.trim(),
                          'time': TimeOfDay.fromDateTime(start).format(context),
                          'deadlineTime': TimeOfDay.fromDateTime(
                            deadline,
                          ).format(context),
                          'lat': pos.latitude,
                          'lng': pos.longitude,
                          'region': savedRegion,
                          'dong': savedDong,
                          'isSafeZone': safeCheck['isSafe'],
                          'safeZoneName': safeCheck['storeName'],
                          'safeZoneDistance': safeCheck['distance'],
                          'currentParticipants': 1,
                          'maxParticipants': _maxParticipants,
                          'deadline': Timestamp.fromDate(deadline),
                          'startsAt': Timestamp.fromDate(start),
                          'expireAt': Timestamp.fromDate(expireTime),
                          'creatorId': user?.uid ?? '',
                          'participants': user != null ? [user.uid] : [],
                          'createdAt': FieldValue.serverTimestamp(),
                        };

                        final meetingRef = await _firestore
                            .collection('meetings')
                            .add(meetingData);
                        await ChatService().createRoomForMeeting(
                          meetingId: meetingRef.id,
                          meetingData: meetingData,
                        );

                        _titleController.clear();
                        _noteController.clear();

                        if (mounted) {
                          Navigator.of(sheetContext).pop(); // 로딩 닫기
                          Navigator.of(sheetContext).pop(); // 시트 닫기
                        }
                      } catch (e) {
                        if (Navigator.of(sheetContext).canPop()) {
                          Navigator.of(sheetContext).pop();
                        }
                        ScaffoldMessenger.of(
                          sheetContext,
                        ).showSnackBar(SnackBar(content: Text('번개 생성 실패: $e')));
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text(
                      "번개 생성",
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 30),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted) {
      setState(() {
        _isSheetOpen = false;
        _tempMarker = null;
      });
    }
  }

  Widget _buildTransportFilter() {
    return SizedBox(
      height: 42,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: _transportOptions.length,
        itemBuilder: (context, index) {
          final option = _transportOptions[index];
          final isSelected = _selectedTransport == option['label'];
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              avatar: Icon(
                option['icon'],
                size: 16,
                color: isSelected ? Colors.white : Colors.green[800],
              ),
              label: Text(
                '${option['label']} ${(option['radius'] / 1000).toInt()}km',
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.black87,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  fontSize: 13,
                ),
              ),
              selected: isSelected,
              selectedColor: Colors.green,
              backgroundColor: Colors.white.withOpacity(0.95),
              elevation: isSelected ? 4 : 1,
              showCheckmark: false,
              onSelected: (bool selected) {
                if (selected) {
                  setState(() {
                    _selectedTransport = option['label'];
                    _currentRadius = option['radius'];
                  });
                }
              },
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_hasLocationPermission == null) {
      return const Scaffold(
        backgroundColor: Colors.white,
        body: Center(child: CircularProgressIndicator(color: Colors.green)),
      );
    }

    if (_hasLocationPermission == false) {
      return Scaffold(
        backgroundColor: Colors.white,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.location_off_rounded,
                size: 80,
                color: Colors.grey[400],
              ),
              const SizedBox(height: 20),
              const Text(
                '동네 번개를 찾으려면\n위치 권한이 꼭 필요해요!',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),
              const Text(
                '스마트폰 설정에서 위치 권한을 허용해 주세요.',
                style: TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 30),
              ElevatedButton.icon(
                onPressed: () => Geolocator.openAppSettings(),
                icon: const Icon(Icons.settings),
                label: const Text('설정으로 이동하기'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // MultiStreamBuilder를 통해 모임 데이터와 안심지킴이집 데이터를 모두 불러옵니다.
    return MultiStreamBuilder(
      streams: [_meetingsStream, _safeZonesStream],
      builder: (context, snapshots) {
        if (!snapshots[0].hasData || !snapshots[1].hasData) {
          return const Center(
            child: CircularProgressIndicator(color: Colors.green),
          );
        }

        final meetingDocs = snapshots[0].data!.docs;
        final safeZoneDocs = snapshots[1].data!.docs;

        final now = DateTime.now();
        final markers = <Marker>{};
        final List<QueryDocumentSnapshot> filteredDocs = [];

        if (_currentP != null) {
          markers.add(
            Marker(
              markerId: const MarkerId("me"),
              position: _currentP!,
              icon: BitmapDescriptor.defaultMarkerWithHue(
                BitmapDescriptor.hueAzure,
              ),
              rotation: _currentHeading,
              anchor: const Offset(0.5, 0.5),
              zIndex: 5,
            ),
          );
        }

        // 안심지킴이집(방패 마커) 상시 노출
        for (var doc in safeZoneDocs) {
          final data = doc.data() as Map<String, dynamic>;
          double lat = data['lat'] ?? 0.0;
          double lng = data['lng'] ?? 0.0;
          if (lat == 0.0 && lng == 0.0) continue;

          // 렌더링 최적화를 위해 현재 반경 + 1km 내에 있는 방패 마커만 띄웁니다.
          double distance = Geolocator.distanceBetween(
            _cameraCenter.latitude,
            _cameraCenter.longitude,
            lat,
            lng,
          );
          if (distance <= _currentRadius + 1000) {
            markers.add(
              Marker(
                markerId: MarkerId('safe_${doc.id}'),
                position: LatLng(lat, lng),
                icon:
                    _safeZoneIcon ??
                    BitmapDescriptor.defaultMarkerWithHue(
                      BitmapDescriptor.hueBlue,
                    ),
                zIndex: 1,
                infoWindow: InfoWindow(
                  title: '🛡️ ${data['name']}',
                  snippet: data['address'],
                ),
              ),
            );
          }
        }

        // 기존 모임(번개) 마커 추가 로직
        for (var doc in meetingDocs) {
          final data = doc.data() as Map<String, dynamic>? ?? {};
          final category = data['category'] ?? '기타';
          bool isUrgent = false;

          if (data['deadline'] != null) {
            DateTime deadline = (data['deadline'] as Timestamp).toDate();
            if (now.isAfter(deadline)) continue;

            final diff = deadline.difference(now);
            if (diff.inMinutes <= 10 && diff.inMinutes > 0) {
              isUrgent = true;
            }
          }

          if (_searchQuery.isNotEmpty) {
            final title = (data['title'] ?? '').toString().toLowerCase();
            final description = (data['description'] ?? '')
                .toString()
                .toLowerCase();
            final query = _searchQuery.toLowerCase();
            if (!title.contains(query) && !description.contains(query)) {
              continue;
            }
          }

          double lat = data['lat'] ?? 0.0;
          double lng = data['lng'] ?? 0.0;
          if (lat == 0.0 && lng == 0.0) continue;

          double distanceInMeters = Geolocator.distanceBetween(
            _cameraCenter.latitude,
            _cameraCenter.longitude,
            lat,
            lng,
          );

          if (distanceInMeters > _currentRadius) {
            continue;
          }

          BitmapDescriptor markerIcon = isUrgent
              ? (_urgentCategoryIcons[category] ??
                    BitmapDescriptor.defaultMarkerWithHue(
                      BitmapDescriptor.hueRed,
                    ))
              : (_categoryIcons[category] ??
                    _boltIcon ??
                    BitmapDescriptor.defaultMarkerWithHue(
                      BitmapDescriptor.hueGreen,
                    ));

          markers.add(
            Marker(
              markerId: MarkerId(doc.id),
              position: LatLng(lat, lng),
              icon: markerIcon,
              zIndex: 10,
              onTap: () => _onMarkerTapped(doc.id, data),
            ),
          );
          filteredDocs.add(doc);
        }

        return Stack(
          children: [
            GoogleMap(
              initialCameraPosition: CameraPosition(
                target: _cameraCenter,
                zoom: 14,
              ),
              onMapCreated: (controller) {
                mapController = controller;
                if (_currentP != null && !_isFirstLocationFetched) {
                  mapController!.animateCamera(
                    CameraUpdate.newLatLngZoom(_currentP!, 13),
                  );
                  _isFirstLocationFetched = true;
                }
              },
              onCameraMove: (CameraPosition position) {
                _cameraCenter = position.target;
                if (_debounce?.isActive ?? false) _debounce!.cancel();
              },
              onCameraIdle: () {
                if (_debounce?.isActive ?? false) _debounce!.cancel();
                _debounce = Timer(const Duration(milliseconds: 500), () {
                  if (mounted) {
                    setState(() {});
                  }
                });
              },
              circles: {
                Circle(
                  circleId: const CircleId('search_radius_circle'),
                  center: _cameraCenter,
                  radius: _currentRadius,
                  fillColor: Colors.green.withOpacity(0.1),
                  strokeColor: Colors.green.withOpacity(0.6),
                  strokeWidth: 2,
                ),
              },
              markers: {...markers, if (_tempMarker != null) _tempMarker!},
              onLongPress: (LatLng tappedPoint) {
                setState(
                  () => _tempMarker = Marker(
                    markerId: const MarkerId("temp"),
                    position: tappedPoint,
                    icon: BitmapDescriptor.defaultMarkerWithHue(
                      BitmapDescriptor.hueRed,
                    ),
                  ),
                );
                _showInputSheet(tappedPoint);
              },
              scrollGesturesEnabled: !_isSheetOpen,
              myLocationEnabled: true,
              myLocationButtonEnabled: true,
              zoomControlsEnabled: true,
              mapToolbarEnabled: false,
              compassEnabled: true,
            ),
            Positioned(
              top: 50,
              left: 0,
              right: 0,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(30),
                            child: BackdropFilter(
                              filter: ui.ImageFilter.blur(
                                sigmaX: 10,
                                sigmaY: 10,
                              ),
                              child: GestureDetector(
                                onTap: _showSearchDialog,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 15,
                                    vertical: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.85),
                                    borderRadius: BorderRadius.circular(30),
                                    border: Border.all(
                                      color: Colors.white.withOpacity(0.3),
                                    ),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Colors.black12,
                                        blurRadius: 10,
                                        offset: Offset(0, 5),
                                      ),
                                    ],
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.search,
                                        color: Colors.green,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          _searchQuery.isEmpty
                                              ? "동네 주변 번개 모임 찾기"
                                              : "검색어: '$_searchQuery'",
                                          style: TextStyle(
                                            color: _searchQuery.isEmpty
                                                ? Colors.grey
                                                : Colors.green[800],
                                            fontWeight: _searchQuery.isEmpty
                                                ? FontWeight.normal
                                                : FontWeight.bold,
                                            fontSize: 16,
                                          ),
                                        ),
                                      ),
                                      if (_searchQuery.isNotEmpty)
                                        GestureDetector(
                                          onTap: () {
                                            setState(() {
                                              _searchQuery = '';
                                              _searchController.clear();
                                            });
                                            ScaffoldMessenger.of(
                                              context,
                                            ).showSnackBar(
                                              const SnackBar(
                                                content: Text("검색 필터를 해제했습니다."),
                                                duration: Duration(seconds: 1),
                                              ),
                                            );
                                          },
                                          child: const Icon(
                                            Icons.cancel,
                                            color: Colors.grey,
                                            size: 20,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: BackdropFilter(
                            filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                            child: GestureDetector(
                              onTap: _openLocationSearch,
                              child: Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.85),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withOpacity(0.3),
                                  ),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Colors.black12,
                                      blurRadius: 10,
                                      offset: Offset(0, 5),
                                    ),
                                  ],
                                ),
                                child: const Icon(
                                  Icons.travel_explore,
                                  color: Colors.green,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _buildTransportFilter(),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: _searchQuery.isEmpty
                          ? Colors.black.withOpacity(0.6)
                          : Colors.green.withOpacity(0.9),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _searchQuery.isEmpty
                          ? "📍 화면 중심 기준 ${(_currentRadius / 1000).toInt()}km 이내 번개"
                          : "🔍 '$_searchQuery' 검색 결과 (화면 중심 ${(_currentRadius / 1000).toInt()}km)",
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 전국 번개 구경: 기존 기능은 유지하고 버튼 크기만 축소
            Positioned(
              bottom: 180,
              right: 20,
              child: Material(
                color: Colors.white,
                elevation: 4,
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  borderRadius: BorderRadius.circular(22),
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => AllMeetupBoardScreen(),
                      ),
                    );
                  },
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.explore, color: Colors.green, size: 18),
                        SizedBox(width: 5),
                        Text(
                          "전국 번개 구경",
                          style: TextStyle(
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              bottom: 110,
              right: 20,
              child: FloatingActionButton(
                heroTag: "myLocationBtn",
                mini: true,
                backgroundColor: Colors.white,
                onPressed: () {
                  if (mapController != null && _currentP != null) {
                    mapController!.animateCamera(
                      CameraUpdate.newLatLngZoom(_currentP!, 13),
                    );
                  }
                },
                child: const Icon(Icons.my_location, color: Colors.blue),
              ),
            ),
            // 긴급 대피: 기존 동작은 유지하고 버튼 크기만 축소
            Positioned(
              bottom: 110,
              left: 20,
              child: Material(
                color: Colors.red[700],
                elevation: 5,
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  borderRadius: BorderRadius.circular(22),
                  onTap: _findNearestSafeZoneAndLaunch,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.directions_run,
                          color: Colors.white,
                          size: 18,
                        ),
                        SizedBox(width: 5),
                        Text(
                          "긴급 대피",
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              bottom: 40,
              left: 0,
              right: 0,
              child: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(30),
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.75),
                        borderRadius: BorderRadius.circular(30),
                      ),
                      child: ElevatedButton.icon(
                        onPressed: () => _showListBottomSheet(filteredDocs),
                        icon: const Icon(
                          Icons.location_on,
                          color: Colors.white,
                          size: 20,
                        ),
                        label: Text(
                          '📍 내 주변 번개 (${filteredDocs.length})',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                            fontSize: 15,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          shadowColor: Colors.transparent,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ),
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

// 여러 개의 Firestore Stream을 동시에 관리해주는 유틸리티 위젯
class MultiStreamBuilder extends StatelessWidget {
  final List<Stream<QuerySnapshot>> streams;
  final Widget Function(BuildContext, List<AsyncSnapshot<QuerySnapshot>>)
  builder;

  const MultiStreamBuilder({
    Key? key,
    required this.streams,
    required this.builder,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return _buildMultiStream(context, streams, []);
  }

  Widget _buildMultiStream(
    BuildContext context,
    List<Stream<QuerySnapshot>> remainingStreams,
    List<AsyncSnapshot<QuerySnapshot>> resolvedSnapshots,
  ) {
    if (remainingStreams.isEmpty) {
      return builder(context, resolvedSnapshots);
    }
    return StreamBuilder<QuerySnapshot>(
      stream: remainingStreams.first,
      builder: (context, snapshot) {
        return _buildMultiStream(context, remainingStreams.sublist(1), [
          ...resolvedSnapshots,
          snapshot,
        ]);
      },
    );
  }
}

/// 동/읍/면 이름을 입력받아 [onSearch]로 좌표를 찾고, 성공하면 그 좌표를 반환하며 닫히는 다이얼로그.
class _LocationSearchDialog extends StatefulWidget {
  final Future<LatLng?> Function(String query) onSearch;

  const _LocationSearchDialog({required this.onSearch});

  @override
  State<_LocationSearchDialog> createState() => _LocationSearchDialogState();
}

class _LocationSearchDialogState extends State<_LocationSearchDialog> {
  final _controller = TextEditingController();
  bool _isSearching = false;
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final query = _controller.text.trim();
    if (query.isEmpty) {
      setState(() => _errorText = '동네 이름을 입력해주세요.');
      return;
    }

    setState(() {
      _isSearching = true;
      _errorText = null;
    });

    try {
      final result = await widget.onSearch(query);
      if (!mounted) return;

      if (result == null) {
        setState(() {
          _isSearching = false;
          _errorText = '해당 지역을 찾을 수 없어요. 다른 동네 이름으로 시도해보세요.';
        });
        return;
      }

      Navigator.of(context).pop(result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSearching = false;
        _errorText = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text(
        '🗺️ 다른 동네로 이동',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '동/읍/면 이름을 입력하면 지도가 그 위치로 이동해요.',
            style: TextStyle(color: Colors.black54, fontSize: 13),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _controller,
            autofocus: true,
            enabled: !_isSearching,
            decoration: InputDecoration(
              hintText: '예: 역삼동, 서초구 반포동',
              filled: true,
              fillColor: Colors.grey[100],
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              prefixIcon: const Icon(
                Icons.location_on_outlined,
                color: Colors.green,
              ),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (_errorText != null) ...[
            const SizedBox(height: 10),
            Text(
              _errorText!,
              style: const TextStyle(color: Colors.red, fontSize: 13),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _isSearching ? null : () => Navigator.pop(context),
          child: const Text('취소', style: TextStyle(color: Colors.grey)),
        ),
        ElevatedButton(
          onPressed: _isSearching ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
          ),
          child: _isSearching
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('이동'),
        ),
      ],
    );
  }
}
