import 'package:flutter/material.dart';
import '../theme/water_theme.dart';

class WateryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color startColor;
  final Color endColor;
  final Color textColor;
  final bool fullWidth;

  const WateryButton({
    super.key,
    required this.label,
    this.icon,
    required this.onPressed,
    this.startColor = const Color(0xFF0EA5E9),
    this.endColor = const Color(0xFF026AA7),
    this.textColor = Colors.white,
    this.fullWidth = true,
  });

  /// High-contrast light watery chip/button (e.g., "Select All" with black text)
  factory WateryButton.light({
    required String label,
    IconData? icon,
    required VoidCallback? onPressed,
    bool fullWidth = false,
  }) {
    return WateryButton(
      label: label,
      icon: icon,
      onPressed: onPressed,
      startColor: const Color(0xFFE0F2FE),
      endColor: const Color(0xFFBAE6FD),
      textColor: WaterTheme.inkDark,
      fullWidth: fullWidth,
    );
  }

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null;

    return SizedBox(
      width: fullWidth ? double.infinity : null,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(28),
        elevation: disabled ? 0 : 4,
        shadowColor: endColor.withValues(alpha: 0.35),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(28),
          splashColor: Colors.white.withValues(alpha: 0.42),
          highlightColor: Colors.white.withValues(alpha: 0.18),
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: disabled
                    ? [Colors.grey.shade300, Colors.grey.shade400]
                    : [startColor, endColor],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.65),
                width: 1.3,
              ),
            ),
            child: Stack(
              children: [
                // Glossy water-drop highlight along the top edge
                Positioned(
                  top: 3,
                  left: 16,
                  right: 16,
                  height: 11,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.white.withValues(alpha: 0.48),
                          Colors.white.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 15,
                  ),
                  child: Row(
                    mainAxisSize:
                        fullWidth ? MainAxisSize.max : MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (icon != null) ...[
                        Icon(
                          icon,
                          color: disabled ? Colors.grey.shade700 : textColor,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        label,
                        style: TextStyle(
                          color: disabled ? Colors.grey.shade700 : textColor,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
