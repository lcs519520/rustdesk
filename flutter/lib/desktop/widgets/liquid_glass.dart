import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

class LiquidGlassColors {
  final bool isDark;
  const LiquidGlassColors(this.isDark);

  static LiquidGlassColors of(BuildContext context) =>
      LiquidGlassColors(Theme.of(context).brightness == Brightness.dark);

  Color get primaryText =>
      isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);
  Color get secondaryText =>
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
  Color get accentBlue =>
      isDark ? const Color(0xFF60A5FA) : const Color(0xFF2575D6);
  Color get accentPink =>
      isDark ? const Color(0xFFF472B6) : const Color(0xFFB65378);
  Color get divider =>
      isDark ? const Color(0x2894B8E8) : const Color(0xFFE3ECF7);
  Color get cardBorder =>
      isDark ? const Color(0x3894B8E8) : const Color(0xD8D7E4F4);
  List<Color> get cardGradient => isDark
      ? const [Color(0xC21D293E), Color(0x9E141E30)]
      : const [Color(0xEBFFFFFF), Color(0xC9F9FCFF)];
  Color get cardShadow =>
      isDark ? const Color(0x4A000000) : const Color(0x143B6496);
  Color get titleBarBg =>
      isDark ? const Color(0xFF0E1523) : const Color(0xFFF9FBFF);
  Color get titleBarBorder =>
      isDark ? const Color(0x2494B8E8) : const Color(0xFFE2ECF8);
  Color get sidebarTint =>
      isDark ? const Color(0x7A131C2D) : const Color(0x99FFFFFF);
}

class LiquidGlassBackdrop extends StatelessWidget {
  final Widget child;
  const LiquidGlassBackdrop({Key? key, required this.child}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Base Ice-White / Midnight Liquid Glass Gradient
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isDark
                  ? const [
                      Color(0xFF0B111C),
                      Color(0xFF121C2E),
                      Color(0xFF0D1524),
                    ]
                  : const [
                      Color(0xFFEDF4FD),
                      Color(0xFFF8FBFF),
                      Color(0xFFEEF4FC),
                    ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
        ),
        // Subtle Top-Right Ice Glow Orb
        Positioned(
          top: -70,
          right: -60,
          child: IgnorePointer(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: isDark
                      ? const [Color(0x303B82F6), Color(0x003B82F6)]
                      : const [Color(0x52BBD9FA), Color(0x00BBD9FA)],
                ),
              ),
            ),
          ),
        ),
        // Subtle Bottom-Left Pearl/Pink Soft Glow Orb
        Positioned(
          bottom: -80,
          left: -50,
          child: IgnorePointer(
            child: Container(
              width: 230,
              height: 230,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: isDark
                      ? const [Color(0x26818CF8), Color(0x00818CF8)]
                      : const [Color(0x3AF7D1E2), Color(0x00F7D1E2)],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class LiquidGlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double radius;
  final double blur;
  final Color? borderColor;

  const LiquidGlassCard({
    Key? key,
    required this.child,
    this.padding,
    this.radius = 16,
    this.blur = 10,
    this.borderColor,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final c = LiquidGlassColors.of(context);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: c.cardShadow,
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: c.cardGradient,
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: borderColor ?? c.cardBorder,
                width: 1.1,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

enum GlassButtonTone { blue, pink, primary }

class LiquidGlassButton extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final GlassButtonTone tone;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double? width;
  final double? height;
  final String? tooltip;

  const LiquidGlassButton({
    Key? key,
    required this.child,
    required this.onTap,
    this.tone = GlassButtonTone.blue,
    this.radius = 10,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
    this.width,
    this.height,
    this.tooltip,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    late final List<Color> colors;
    late final Color border;
    late final Color shadow;

    switch (tone) {
      case GlassButtonTone.blue:
        colors = isDark
            ? const [Color(0x3D3B82F6), Color(0x242563EB)]
            : const [Color(0xF5F1F8FF), Color(0xE8DDECFD)];
        border = isDark ? const Color(0x5260A5FA) : const Color(0xB8AACBEE);
        shadow = isDark ? const Color(0x22000000) : const Color(0x14457BB8);
        break;
      case GlassButtonTone.pink:
        colors = isDark
            ? const [Color(0x38EC4899), Color(0x22DB2777)]
            : const [Color(0xF5FFF3F7), Color(0xE8F9E2EC)];
        border = isDark ? const Color(0x4DF472B6) : const Color(0xC2E4BECF);
        shadow = isDark ? const Color(0x22000000) : const Color(0x12A05274);
        break;
      case GlassButtonTone.primary:
        colors = isDark
            ? const [Color(0xFF3B8DF2), Color(0xFF2563EB)]
            : const [Color(0xFF4A9AF8), Color(0xFF2570D8)];
        border = isDark ? const Color(0x6693C5FD) : const Color(0x88FFFFFF);
        shadow = isDark ? const Color(0x402563EB) : const Color(0x332570D8);
        break;
    }

    Widget btn = Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(radius),
      child: Ink(
        width: width,
        height: height,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: colors,
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: border, width: 1),
          boxShadow: [
            BoxShadow(
              color: shadow,
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(radius),
          onTap: onTap,
          child: Padding(
            padding: padding,
            child: Center(child: child),
          ),
        ),
      ),
    );

    if (tooltip != null && tooltip!.isNotEmpty) {
      btn = Tooltip(message: tooltip!, child: btn);
    }
    return btn;
  }
}

class LiquidGlassThemeFadeHost extends StatefulWidget {
  final Widget child;
  final void Function(Future<void> Function(VoidCallback applyTheme) handler)
      onRegister;

  const LiquidGlassThemeFadeHost({
    Key? key,
    required this.child,
    required this.onRegister,
  }) : super(key: key);

  @override
  State<LiquidGlassThemeFadeHost> createState() =>
      _LiquidGlassThemeFadeHostState();
}

class _LiquidGlassThemeFadeHostState extends State<LiquidGlassThemeFadeHost>
    with SingleTickerProviderStateMixin {
  final GlobalKey _repaintKey = GlobalKey();
  late final AnimationController _fadeCtrl;
  late final Animation<double> _fadeAnim;
  dynamic _prevSnapshot;
  double _snapshotDpr = 1.0;

  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
    );
    _fadeAnim = CurvedAnimation(
      parent: _fadeCtrl,
      curve: Curves.easeInOutCubic,
    );
    _fadeCtrl.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        final old = _prevSnapshot;
        if (mounted) {
          setState(() => _prevSnapshot = null);
        }
        old?.dispose();
      }
    });
    widget.onRegister(_runTransition);
  }

  @override
  void dispose() {
    _prevSnapshot?.dispose();
    _fadeCtrl.dispose();
    super.dispose();
  }

  Future<void> _runTransition(VoidCallback applyTheme) async {
    dynamic snap;
    double dpr = 1.0;
    try {
      final ctx = _repaintKey.currentContext;
      final ro = ctx?.findRenderObject();
      if (ro is RenderRepaintBoundary && ctx != null) {
        dpr = View.of(ctx).devicePixelRatio;
        snap = await ro.toImage(pixelRatio: dpr);
      }
    } catch (_) {
      snap = null;
    }

    if (!mounted) {
      snap?.dispose();
      applyTheme();
      return;
    }

    final old = _prevSnapshot;
    setState(() {
      _prevSnapshot = snap;
      _snapshotDpr = dpr;
    });
    applyTheme();
    old?.dispose();

    if (snap != null) {
      _fadeCtrl.forward(from: 0.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          key: _repaintKey,
          child: widget.child,
        ),
        if (_prevSnapshot != null)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _fadeAnim,
                builder: (context, _) {
                  return Opacity(
                    opacity: (1.0 - _fadeAnim.value).clamp(0.0, 1.0),
                    child: RawImage(
                      image: _prevSnapshot,
                      scale: _snapshotDpr,
                      fit: BoxFit.fill,
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}
