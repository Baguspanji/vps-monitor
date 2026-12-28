import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/theme.dart';

/// Grafik garis CPU/RAM/Disk (%) dengan CustomPainter, tanpa chart library.
class HistoryChart extends StatelessWidget {
  const HistoryChart({super.key, required this.points, required this.range});

  final List<HistoryPoint> points;
  final String range;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (points.length < 2) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        child: Column(
          children: [
            Icon(
              LucideIcons.activity,
              size: 30,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            Text(
              'Data riwayat belum cukup untuk digambar.',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            Text(
              'Tunggu agent mengirim beberapa sampel; grafik terisi otomatis.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    final last = points.last;
    final withDate = range == '7d';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 6,
          children: [
            _Legend(
              color: AppColors.emerald,
              label: 'CPU',
              value: formatPercent(last.cpuPercent),
            ),
            _Legend(
              color: AppColors.sky,
              label: 'RAM',
              value: formatPercent(last.memPercent),
            ),
            _Legend(
              color: AppColors.amber,
              label: 'Disk',
              value: formatPercent(last.diskPercent),
            ),
          ],
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 190,
          child: CustomPaint(
            painter: _ChartPainter(
              points: points,
              gridColor: scheme.outlineVariant,
              labelColor: scheme.onSurfaceVariant,
            ),
            size: Size.infinite,
          ),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 36),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                points.first.timestamp == null
                    ? ''
                    : formatChartTime(
                        points.first.timestamp!,
                        withDate: withDate,
                      ),
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
              Text(
                points.last.timestamp == null
                    ? ''
                    : formatChartTime(
                        points.last.timestamp!,
                        withDate: withDate,
                      ),
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({
    required this.color,
    required this.label,
    required this.value,
  });

  final Color color;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 3.5,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          '$label $value',
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.points,
    required this.gridColor,
    required this.labelColor,
  });

  final List<HistoryPoint> points;
  final Color gridColor;
  final Color labelColor;

  static const _leftPad = 36.0;
  static const _topPad = 6.0;
  static const _bottomPad = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    final chartWidth = size.width - _leftPad;
    final chartHeight = size.height - _topPad - _bottomPad;
    if (chartWidth <= 0 || chartHeight <= 0) return;

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.7)
      ..strokeWidth = 1;

    // Garis bantu + label sumbu Y: 0, 25, 50, 75, 100 (%).
    for (final level in [0, 25, 50, 75, 100]) {
      final y = _topPad + chartHeight * (1 - level / 100);
      canvas.drawLine(Offset(_leftPad, y), Offset(size.width, y), gridPaint);
      final text = TextPainter(
        text: TextSpan(
          text: '$level%',
          style: TextStyle(fontSize: 10.5, color: labelColor),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(
        canvas,
        Offset(_leftPad - text.width - 6, y - text.height / 2),
      );
    }

    void drawSeries(double Function(HistoryPoint) value, Color color) {
      final path = Path();
      final fillPath = Path();
      for (var i = 0; i < points.length; i++) {
        final x = _leftPad + chartWidth * i / (points.length - 1);
        final v = value(points[i]).clamp(0, 100).toDouble();
        final y = _topPad + chartHeight * (1 - v / 100);
        if (i == 0) {
          path.moveTo(x, y);
          fillPath.moveTo(x, _topPad + chartHeight);
          fillPath.lineTo(x, y);
        } else {
          path.lineTo(x, y);
          fillPath.lineTo(x, y);
        }
      }
      fillPath
        ..lineTo(size.width, _topPad + chartHeight)
        ..close();
      canvas.drawPath(fillPath, Paint()..color = color.withValues(alpha: 0.07));
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 2.2
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
      final lastValue = value(points.last).clamp(0, 100).toDouble();
      final lastY = _topPad + chartHeight * (1 - lastValue / 100);
      canvas.drawCircle(
        Offset(size.width - 1, lastY),
        3.4,
        Paint()..color = color,
      );
    }

    drawSeries((p) => p.diskPercent, AppColors.amber);
    drawSeries((p) => p.memPercent, AppColors.sky);
    drawSeries((p) => p.cpuPercent, AppColors.emerald);
  }

  @override
  bool shouldRepaint(_ChartPainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.gridColor != gridColor ||
      oldDelegate.labelColor != labelColor;
}
