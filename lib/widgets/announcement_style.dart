import 'package:flutter/material.dart';

/// Colours and icons shared by the admin list and the customer banner.
({Color color, IconData icon, String label}) announcementStyle(String kind) {
  switch (kind) {
    case 'delay':
      return (
      color: Colors.orange.shade800,
      icon: Icons.schedule,
      label: 'Delivery delay'
      );
    case 'no_delivery':
      return (
      color: Colors.red.shade700,
      icon: Icons.block,
      label: 'No delivery'
      );
    case 'emergency':
      return (
      color: Colors.red.shade700,
      icon: Icons.warning_amber_rounded,
      label: 'Emergency'
      );
    default:
      return (
      color: Colors.blue.shade700,
      icon: Icons.info_outline,
      label: 'Notice'
      );
  }
}
