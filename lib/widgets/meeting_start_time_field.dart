import 'package:flutter/material.dart';

/// 오늘 모임의 시작 시간 또는 참여 신청 마감 시간을 고르는 시간 전용 입력 위젯입니다.
/// 날짜 선택은 제공하지 않고, 선택한 날짜는 내부적으로 오늘로 설정합니다.
class MeetingStartTimeField extends StatefulWidget {
  final ValueChanged<DateTime> onChanged;
  final String title;
  final String emptyText;
  final String description;
  final String pickerHelpText;
  final String selectedSuffix;
  final Color accentColor;
  final IconData icon;
  final int minimumMinutesAhead;

  const MeetingStartTimeField({
    super.key,
    required this.onChanged,
    this.title = '모임 시작 시간',
    this.emptyText = '시작 시간 선택하기',
    this.description = '오늘 이 시간에 모임을 시작해요.',
    this.pickerHelpText = '오늘 모임이 시작될 시간을 선택해주세요',
    this.selectedSuffix = '시작',
    this.accentColor = Colors.green,
    this.icon = Icons.schedule,
    this.minimumMinutesAhead = 2,
  });

  @override
  State<MeetingStartTimeField> createState() => _MeetingStartTimeFieldState();
}

class _MeetingStartTimeFieldState extends State<MeetingStartTimeField> {
  DateTime? _selectedDateTime;

  TimeOfDay _getInitialTime() {
    final now = DateTime.now();
    var suggested = now.add(const Duration(minutes: 30));

    // 날짜 선택을 제공하지 않으므로, 자정 직전에는 오늘의 마지막 시간으로 안내합니다.
    if (suggested.year != now.year ||
        suggested.month != now.month ||
        suggested.day != now.day) {
      suggested = DateTime(now.year, now.month, now.day, 23, 59);
    }

    return TimeOfDay.fromDateTime(suggested);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedDateTime == null
          ? _getInitialTime()
          : TimeOfDay.fromDateTime(_selectedDateTime!),
      helpText: widget.pickerHelpText,
      cancelText: '취소',
      confirmText: '시간 선택',
    );

    if (picked == null || !mounted) return;

    final now = DateTime.now();
    final selected = DateTime(
      now.year,
      now.month,
      now.day,
      picked.hour,
      picked.minute,
    );
    final minimumAllowedTime = DateTime.now().add(
      Duration(minutes: widget.minimumMinutesAhead),
    );

    // 모임은 오늘 안에 시작하고 마감하는 일정으로 처리합니다.
    if (!selected.isAfter(minimumAllowedTime)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '현재보다 ${widget.minimumMinutesAhead}분 이상 뒤의 오늘 시간으로 선택해주세요.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() => _selectedDateTime = selected);
    widget.onChanged(selected);
  }

  @override
  Widget build(BuildContext context) {
    final timeText = _selectedDateTime == null
        ? widget.emptyText
        : '오늘 ${TimeOfDay.fromDateTime(_selectedDateTime!).format(context)} ${widget.selectedSuffix}';

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: widget.accentColor.withOpacity(0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.accentColor.withOpacity(0.30)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _pickTime,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Icon(widget.icon, color: widget.accentColor, size: 24),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      timeText,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: _selectedDateTime == null
                            ? widget.accentColor
                            : Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      widget.description,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.black54,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.access_time, color: widget.accentColor),
            ],
          ),
        ),
      ),
    );
  }
}
