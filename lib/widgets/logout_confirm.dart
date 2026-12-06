import 'package:flutter/material.dart';
import '../services/translations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Shows a "Are you sure?" dialog. Returns true only if the user taps Log out.
Future<bool> confirmLogout(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(tr('Log out?')),
      content: Text(tr('Are you sure you want to log out?')),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.red),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(tr('Log out')),
        ),
      ],
    ),
  );
  return result == true;
}

/// Use this on EVERY logout button (customer, driver, admin).
Future<void> logoutWithConfirmation(BuildContext context) async {
  if (await confirmLogout(context)) {
    await Supabase.instance.client.auth.signOut();
  }
}