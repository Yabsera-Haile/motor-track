import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/models.dart';
import '../data/phone.dart';

const _channel = MethodChannel('motor_track/phone');

/// "Call": opens the phone's dialer with the driver's number filled in
/// (Android ACTION_DIAL). Nothing is dialled until the person taps call there,
/// so the app needs no call permission. Without a usable number it says so.
Future<void> callDriver(BuildContext context, Vehicle v, {VoidCallback? onEdit}) async {
  final messenger = ScaffoldMessenger.of(context);
  final number = normalizePhone(v.phone);
  if (number == null) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          v.phone.trim().isEmpty
              ? '${v.plate} has no phone number. Add the driver\'s number to call them.'
              : '${v.plate}\'s phone number (${v.phone.trim()}) isn\'t complete. Fix it to call the driver.',
        ),
        action: onEdit == null ? null : SnackBarAction(label: 'Edit', onPressed: onEdit),
      ),
    );
    return;
  }
  var opened = false;
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      opened = await _channel.invokeMethod<bool>('dial', {'number': number}) ?? false;
    } on PlatformException {
      opened = false;
    } on MissingPluginException {
      opened = false;
    }
  }
  if (!opened) {
    messenger.showSnackBar(
      SnackBar(content: Text('Couldn\'t open the phone app. The number is ${displayPhone(number)}.')),
    );
  }
}

/// The Call button, sized to sit next to "Message driver".
class CallButton extends StatelessWidget {
  const CallButton({super.key, required this.onPressed, this.compact = false});
  final VoidCallback onPressed;

  /// Smaller, for alert cards.
  final bool compact;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(Icons.call_outlined, size: compact ? 18 : 20),
    label: const Text('Call'),
    style: compact
        ? OutlinedButton.styleFrom(minimumSize: const Size(0, 38), padding: const EdgeInsets.symmetric(horizontal: 14))
        : null,
  );
}
