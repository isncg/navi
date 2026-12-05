import 'package:flutter/material.dart';

/// Central palette for the production UI. Deep slate surfaces over satellite
/// imagery, a single blue accent for interaction, amber for recorded tracks.
class NaviColors {
  static const bg = Color(0xFF0A0E13);
  static const surface = Color(0xFF151A21);
  static const surfaceAlt = Color(0xFF1D242D);
  static const card = Color(0xF2151A21);
  static const primary = Color(0xFF3B82F6);
  static const primarySoft = Color(0x293B82F6);
  static const danger = Color(0xFFFF5254);
  static const dangerSoft = Color(0x29FF5254);
  static const warn = Color(0xFFFFB020);
  static const warnSoft = Color(0x29FFB020);
  static const success = Color(0xFF33C48D);
  static const successSoft = Color(0x2933C48D);
  static const track = Color(0xFFFFD43B);
  static const load = Color(0xFFB388FF);
  static const loadSoft = Color(0x29B388FF);
  static const text = Color(0xFFF5F7FA);
  static const textDim = Color(0xFF98A2AE);
  static const textFaint = Color(0xFF6B7785);
  static const divider = Color(0x1FFFFFFF);
}

ThemeData buildNaviTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: NaviColors.primary,
        brightness: Brightness.dark,
      ).copyWith(
        primary: NaviColors.primary,
        surface: NaviColors.surface,
        error: NaviColors.danger,
        onSurface: NaviColors.text,
      );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: NaviColors.bg,
    textTheme: ThemeData.dark().textTheme.apply(
      bodyColor: NaviColors.text,
      displayColor: NaviColors.text,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        foregroundColor: NaviColors.text,
        side: const BorderSide(color: NaviColors.divider),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: NaviColors.primary,
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: NaviColors.textDim,
        highlightColor: NaviColors.divider,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: NaviColors.surfaceAlt,
      isDense: true,
      hintStyle: const TextStyle(color: NaviColors.textFaint, fontSize: 13.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: NaviColors.primary),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: NaviColors.divider,
      thickness: 1,
      space: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: NaviColors.surfaceAlt,
      contentTextStyle: const TextStyle(color: NaviColors.text, fontSize: 13),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      decoration: BoxDecoration(
        color: NaviColors.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: NaviColors.divider),
      ),
      textStyle: const TextStyle(color: NaviColors.text, fontSize: 11),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: NaviColors.primary,
      linearMinHeight: 4,
    ),
  );
}

/// Floating card used for every control cluster on the map.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.radius = 16,
    this.margin = EdgeInsets.zero,
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final EdgeInsetsGeometry margin;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: color ?? NaviColors.card,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: NaviColors.divider),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

/// Circular/square action button that sits on top of the map.
class MapIconButton extends StatelessWidget {
  const MapIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.active = false,
    this.danger = false,
    this.size = 44,
    this.iconSize = 20,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  final bool danger;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final iconColor = onPressed == null
        ? NaviColors.textFaint
        : active
        ? Colors.white
        : danger
        ? NaviColors.danger
        : NaviColors.text;
    return Tooltip(
      message: tooltip,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: active ? NaviColors.primary : NaviColors.card,
          borderRadius: BorderRadius.circular(size * 0.32),
          border: Border.all(
            color: active ? Colors.transparent : NaviColors.divider,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x55000000),
              blurRadius: 14,
              offset: Offset(0, 5),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(size * 0.32),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Icon(icon, size: iconSize, color: iconColor),
          ),
        ),
      ),
    );
  }
}

/// Large numeric readout used inside the live panels.
class StatValue extends StatelessWidget {
  const StatValue({
    super.key,
    required this.label,
    required this.value,
    this.color,
    this.large = false,
  });

  final String label;
  final String value;
  final Color? color;
  final bool large;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: large ? 22 : 17,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.2,
            color: color ?? NaviColors.text,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: const TextStyle(fontSize: 10.5, color: NaviColors.textDim),
        ),
      ],
    );
  }
}

/// Visual scale bar, drawn with ticks at both ends.
class ScaleBar extends StatelessWidget {
  const ScaleBar({super.key, required this.label, required this.width});

  final String label;
  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 6),
      decoration: BoxDecoration(
        color: NaviColors.card,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: NaviColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 9.5,
              color: NaviColors.textDim,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: width,
            height: 5,
            child: const CustomPaint(painter: _ScaleBarPainter()),
          ),
        ],
      ),
    );
  }
}

class _ScaleBarPainter extends CustomPainter {
  const _ScaleBarPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white70
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.square;
    final y = size.height - 1;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    canvas.drawLine(Offset(0, 0), Offset(0, y), paint);
    canvas.drawLine(Offset(size.width, 0), Offset(size.width, y), paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Consistent modal sheet shell: drag handle, title row, close button.
Future<T?> showNaviSheet<T>(
  BuildContext context, {
  required String title,
  String? subtitle,
  required Widget child,
}) {
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    barrierColor: const Color(0x99000000),
    builder: (sheetContext) {
      final bottomInset = MediaQuery.of(sheetContext).viewInsets.bottom;
      return Align(
        alignment: Alignment.bottomCenter,
        child: AnimatedPadding(
          duration: const Duration(milliseconds: 160),
          padding: EdgeInsets.only(bottom: bottomInset),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              decoration: const BoxDecoration(
                color: NaviColors.surface,
                borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
                border: Border(top: BorderSide(color: NaviColors.divider)),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    title,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                  if (subtitle != null) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: NaviColors.textDim,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: '关闭',
                              icon: const Icon(Icons.close_rounded, size: 20),
                              onPressed: () => Navigator.of(sheetContext).pop(),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        child,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
