/// 신고 확정 횟수와 서로 다른 차단자 수를 합산해 단계별 제재를 계산합니다.
/// 같은 사람이 같은 대상을 반복 차단해도 차단 기록은 1회만 계산됩니다.
import 'package:cloud_firestore/cloud_firestore.dart';

class ModerationSanction {
  final int violationCount;
  final String label;
  final int? restrictionDays;
  final bool permanent;
  final String message;

  const ModerationSanction({
    required this.violationCount,
    required this.label,
    required this.restrictionDays,
    required this.permanent,
    required this.message,
  });
}

class ModerationPolicy {
  ModerationPolicy._();

  static DateTime? readDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  /// 서로 다른 사용자 3명에게 차단될 때마다 제재 단계 1회로 환산합니다.
  static int blockStrikeCount(int uniqueBlockCount) {
    if (uniqueBlockCount <= 0) return 0;
    final rawCount = uniqueBlockCount ~/ 3;
    return rawCount > 5 ? 5 : rawCount;
  }

  /// 관리자에게 확정된 신고 사건 수 + 차단 환산 횟수
  static int effectiveStrikeCount({
    required int confirmedViolationCount,
    required int uniqueBlockCount,
  }) {
    final total = confirmedViolationCount + blockStrikeCount(uniqueBlockCount);
    return total > 5 ? 5 : total;
  }

  /// true이면 현재 시점에 실제 이용 제한이 적용 중입니다.
  static bool isRestricted(Map<String, dynamic>? userData, {DateTime? now}) {
    if (userData == null) return false;
    if (userData['permanentRestriction'] == true) return true;
    final currentTime = now ?? DateTime.now();
    final until = readDate(userData['restrictionUntil']);
    if (until != null) return until.isAfter(currentTime);
    return userData['accountStatus'] == 'restricted' &&
        userData['needsAdminReview'] == true;
  }

  static DateTime? restrictionUntil(Map<String, dynamic>? userData) {
    if (userData == null) return null;
    return readDate(userData['restrictionUntil']);
  }

  /// 누적 제재: 1단계 경고, 2단계 3일, 3단계 7일,
  /// 4단계 14일, 5단계 이상 30일 제한.
  static ModerationSanction sanctionFor(int strikeCount) {
    if (strikeCount <= 1) {
      return const ModerationSanction(
        violationCount: 1,
        label: '1차 경고',
        restrictionDays: null,
        permanent: false,
        message: '운영 정책 관련 누적 신호가 확인되어 1차 경고가 부여되었습니다.',
      );
    }
    if (strikeCount == 2) {
      return const ModerationSanction(
        violationCount: 2,
        label: '2차 · 3일 모임 참여 제한',
        restrictionDays: 3,
        permanent: false,
        message: '모임 생성·참여·대기 신청 및 채팅 이용이 3일간 제한됩니다.',
      );
    }
    if (strikeCount == 3) {
      return const ModerationSanction(
        violationCount: 3,
        label: '3차 · 7일 모임 참여 제한',
        restrictionDays: 7,
        permanent: false,
        message: '모임 생성·참여·대기 신청 및 채팅 이용이 7일간 제한됩니다.',
      );
    }
    if (strikeCount == 4) {
      return const ModerationSanction(
        violationCount: 4,
        label: '4차 · 14일 모임 참여 제한',
        restrictionDays: 14,
        permanent: false,
        message: '모임 생성·참여·대기 신청 및 채팅 이용이 14일간 제한됩니다.',
      );
    }
    return ModerationSanction(
      violationCount: strikeCount,
      label: '5차 이상 · 30일 모임 참여 제한',
      restrictionDays: 30,
      permanent: false,
      message: '반복적인 운영 정책 관련 누적으로 모임 생성·참여·대기 신청 및 채팅 이용이 30일간 제한됩니다.',
    );
  }

  /// 제한 중 새 제재가 적용되면 기존 만료 시점 이후로 기간을 이어 붙입니다.
  static DateTime addRestrictionDays({
    required DateTime now,
    required DateTime? currentUntil,
    required int days,
  }) {
    final base = currentUntil != null && currentUntil.isAfter(now)
        ? currentUntil
        : now;
    return base.add(Duration(days: days));
  }
}
