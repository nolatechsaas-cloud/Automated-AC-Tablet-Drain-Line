// Apple-style look and feel (after the "apple-design" skill: WWDC fluid-interface rules).
// - Feedback on pointer-down, continuous, interruptible: Pressable animates from the current value with a spring.
// - Critically damped springs (no overshoot), response ~0.3 s.
// - Translucent blurred bars ("materials") over content; grouped inset lists.
// - Size-specific letter spacing (tighter for big text), tight heading leading.
// - Rubber-band scrolling at the ends; iOS-style page slide with edge swipe back.
// - Reduced motion: no scaling, just a dim.
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

const kAccent = Color(0xFF0A84A0); // teal, close to iOS system teal but readable on white

/// Critically damped spring with the given response (seconds), as in SwiftUI's .spring(response:dampingFraction:).
SpringDescription spring({double response = 0.3, double damping = 1.0}) {
  final stiffness = math.pow(2 * math.pi / response, 2).toDouble();
  return SpringDescription.withDampingRatio(mass: 1, stiffness: stiffness, ratio: damping);
}

TextTheme _appleText(TextTheme base, Color ink) {
  // letter spacing in logical px, after Apple's size-specific tracking (SF Pro), approximated
  TextStyle? t(TextStyle? s, double size, FontWeight w, double tracking, double height) => s?.copyWith(
    fontSize: size,
    fontWeight: w,
    letterSpacing: tracking * 0.5, // Roboto needs about half SF's tracking
    height: height,
    color: ink,
  );
  return base.copyWith(
    displayLarge: t(base.displayLarge, 56, FontWeight.w700, -1.2, 1.05),
    displayMedium: t(base.displayMedium, 44, FontWeight.w700, -0.9, 1.08),
    displaySmall: t(base.displaySmall, 34, FontWeight.w700, -0.4, 1.1),
    headlineMedium: t(base.headlineMedium, 28, FontWeight.w700, -0.4, 1.12),
    headlineSmall: t(base.headlineSmall, 22, FontWeight.w700, -0.3, 1.15),
    titleLarge: t(base.titleLarge, 20, FontWeight.w600, -0.3, 1.2),
    titleMedium: t(base.titleMedium, 17, FontWeight.w600, -0.4, 1.25),
    titleSmall: t(base.titleSmall, 15, FontWeight.w600, -0.2, 1.25),
    bodyLarge: t(base.bodyLarge, 17, FontWeight.w400, -0.4, 1.3),
    bodyMedium: t(base.bodyMedium, 15, FontWeight.w400, -0.2, 1.33),
    bodySmall: t(base.bodySmall, 13, FontWeight.w400, -0.1, 1.33)?.copyWith(color: ink.withValues(alpha: 0.6)),
    labelLarge: t(base.labelLarge, 17, FontWeight.w600, -0.4, 1.2),
    labelMedium: t(base.labelMedium, 13, FontWeight.w500, -0.1, 1.2)?.copyWith(color: ink.withValues(alpha: 0.6)),
  );
}

ThemeData appleTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final bg = dark ? const Color(0xFF000000) : const Color(0xFFF2F2F7); // grouped background
  final card = dark ? const Color(0xFF1C1C1E) : Colors.white;
  final ink = dark ? Colors.white : const Color(0xFF000000);
  final scheme = ColorScheme.fromSeed(seedColor: kAccent, brightness: b).copyWith(
    primary: dark ? const Color(0xFF40C8E0) : kAccent,
    surface: card,
    surfaceContainerLow: card,
    surfaceContainerHighest: dark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
    error: dark ? const Color(0xFFFF453A) : const Color(0xFFFF3B30),
  );
  final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: b);
  final shape12 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  return base.copyWith(
    scaffoldBackgroundColor: bg,
    splashFactory: NoSplash.splashFactory, // feedback comes from Pressable, on pointer-down
    highlightColor: Colors.transparent,
    textTheme: _appleText(base.textTheme, ink),
    cardTheme: CardThemeData(
      color: card,
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      foregroundColor: ink,
      titleTextStyle: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: -0.2, color: ink),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 50),
        shape: shape12,
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: -0.2),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 50),
        shape: shape12,
        side: BorderSide(color: ink.withValues(alpha: 0.15)),
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w500, letterSpacing: -0.2),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(textStyle: const TextStyle(fontSize: 17, letterSpacing: -0.2)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: card,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: scheme.primary,
      titleTextStyle: TextStyle(fontSize: 17, letterSpacing: -0.2, color: ink),
      subtitleTextStyle: TextStyle(fontSize: 13, letterSpacing: 0, color: ink.withValues(alpha: 0.6)),
      leadingAndTrailingTextStyle: TextStyle(fontSize: 15, letterSpacing: 0, color: ink.withValues(alpha: 0.6)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: dark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
    ),
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (context) => const Icon(Icons.arrow_back_ios_new, size: 20), // iOS-style chevron
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: CupertinoPageTransitionsBuilder(), // slide in/out the same path, edge swipe back
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      },
    ),
  );
}

/// Rubber-band overscroll everywhere instead of the Android glow / hard stop.
class AppleScroll extends MaterialScrollBehavior {
  const AppleScroll();
  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
  @override
  Widget buildOverscrollIndicator(BuildContext context, Widget child, ScrollableDetails details) => child;
}

/// Scales down the moment a finger lands (not on release), springs back from wherever it is.
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;

  /// For wrapping a button that handles its own tap: give feedback only.
  final bool feedbackOnly;
  const Pressable({super.key, required this.child, this.onTap, this.pressedScale = 0.97, this.feedbackOnly = false});

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController.unbounded(vsync: this, value: 1);

  void _to(double target) {
    // interruptible: start from the current on-screen value and keep its velocity
    _c.animateWith(SpringSimulation(spring(response: 0.3), _c.value, target, _c.velocity));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final enabled = widget.onTap != null || widget.feedbackOnly;
    return Listener(
      onPointerDown: enabled ? (_) => _to(widget.pressedScale) : null,
      onPointerUp: enabled ? (_) => _to(1) : null,
      onPointerCancel: enabled ? (_) => _to(1) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.feedbackOnly ? null : widget.onTap,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, child) {
            final pressed = (1 - _c.value) / (1 - widget.pressedScale); // 0..1
            return reduce
                ? Opacity(opacity: 1 - 0.3 * pressed.clamp(0.0, 1.0), child: child)
                : Transform.scale(scale: _c.value, child: child);
          },
          child: widget.child,
        ),
      ),
    );
  }
}

/// Translucent, blurred bar material (thicker material = more blur), like a UINavigationBar.
class GlassBar extends StatelessWidget implements PreferredSizeWidget {
  final Widget? title;
  final List<Widget>? actions;
  const GlassBar({super.key, this.title, this.actions});

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final reduceTransparency = MediaQuery.maybeHighContrastOf(context) ?? false;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: AppBar(
          title: title,
          actions: actions,
          backgroundColor: bg.withValues(alpha: reduceTransparency ? 1 : 0.72),
        ),
      ),
    );
  }
}

/// iOS-style big bold title that sits in the scrolling content.
class LargeTitle extends StatelessWidget {
  final String text;
  const LargeTitle(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 10),
    child: Text(text, style: Theme.of(context).textTheme.displaySmall),
  );
}

/// Small grey caps-free section header above a grouped list, as in iOS Settings.
class SectionHeader extends StatelessWidget {
  final String text;
  const SectionHeader(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
    child: Text(text, style: Theme.of(context).textTheme.labelMedium),
  );
}
