import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/services/mobile_background.dart';
import '../../../icons/broken_icons.dart';
import '../../../theme/app_font_weights.dart';
import '../providers/openhands_provider.dart';

/// Android background survival controls for the OpenHands client.
class OpenHandsBatteryPage extends StatefulWidget {
  const OpenHandsBatteryPage({super.key});

  @override
  State<OpenHandsBatteryPage> createState() => _OpenHandsBatteryPageState();
}

class _OpenHandsBatteryPageState extends State<OpenHandsBatteryPage>
    with WidgetsBindingObserver {
  final MobileBackgroundCoordinator _background =
      MobileBackgroundCoordinator.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _background.addListener(_refresh);
    unawaited(_background.initialize().then((_) => _background.refreshStatus()));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _background.removeListener(_refresh);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_background.refreshStatus());
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _permission(String permission) async {
    await _background.requestPermission(permission);
    await _background.refreshStatus();
  }

  Future<void> _open(String destination) async {
    await _background.openSettings(destination);
    await _background.refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<OpenHandsProvider>();
    final status = _background.status;
    final scheme = Theme.of(context).colorScheme;
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;

    return Scaffold(
      appBar: AppBar(
        title: Text(isIOS ? 'Background & alerts' : 'Background & battery'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _Intro(
            icon: isIOS ? Broken.mobile : Broken.battery_charging,
            text: isIOS
                ? 'iOS suspends the app a few seconds after you leave it, so the '
                      'OpenHands stream only runs while Handoff is open. Turns '
                      'that finish in the background arrive as a notification, '
                      'and the stream reconnects as soon as you come back.'
                : 'Handoff keeps one foreground service alive so its '
                      'OpenHands sockets and history sync continue while the '
                      'screen is off. Exempting the app from battery '
                      'optimisation and allowing autostart is the maximum '
                      'Android lets an app request.',
          ),
          const SizedBox(height: 18),
          const _SectionLabel('STATUS'),
          _Card(
            children: [
              if (!isIOS)
                _StatusRow(
                  icon: Broken.play_circle,
                  label: 'Foreground service',
                  value: status.flag('foregroundServiceActive')
                      ? 'Running'
                      : 'Stopped',
                  good: status.flag('foregroundServiceActive'),
                ),
              if (!isIOS)
                _StatusRow(
                  icon: Broken.battery_full,
                  label: 'Battery optimisation',
                  value: status.flag('batteryExempt') ? 'Exempt' : 'Optimised',
                  good: status.flag('batteryExempt'),
                ),
              _StatusRow(
                icon: Broken.notification,
                label: 'Notifications',
                value: status.flag('notificationsAuthorized')
                    ? 'Allowed'
                    : 'Blocked',
                good: status.flag('notificationsAuthorized'),
              ),
              _StatusRow(
                icon: Broken.global,
                label: 'Network',
                value: provider.networkAvailable ? 'Online' : 'Offline',
                good: provider.networkAvailable,
              ),
              _StatusRow(
                icon: Broken.message,
                label: 'Tracked conversations',
                value: '${provider.conversations.length}',
                good: true,
              ),
              if (isIOS)
                _StatusRow(
                  icon: Broken.play_circle,
                  label: 'Live stream',
                  value: provider.active == null
                      ? 'No conversation open'
                      : provider.activeSandboxOffline
                      ? 'Sandbox asleep'
                      : 'Streaming',
                  good:
                      provider.active != null &&
                      !provider.activeSandboxOffline,
                ),
            ],
          ),
          const SizedBox(height: 18),
          const _SectionLabel('PERMISSIONS'),
          _Card(
            children: [
              if (!isIOS)
                _ActionRow(
                  icon: Broken.battery_full,
                  label: 'Ignore battery optimisation',
                  detail: status.flag('batteryExempt')
                      ? 'Already exempt'
                      : 'Tap to open the Android prompt',
                  onTap: () => _permission('battery'),
                ),
              _ActionRow(
                icon: Broken.notification,
                label: 'Allow notifications',
                detail: status.flag('notificationsAuthorized')
                    ? 'Already allowed'
                    : isIOS
                    ? 'Needed for finished/failed alerts while the app is closed'
                    : 'Needed for agent finished/failed alerts',
                onTap: () => _permission('notifications'),
              ),
              if (!isIOS)
                _ActionRow(
                  icon: Broken.mobile,
                  label: 'Autostart settings',
                  detail: status.text('manufacturer').isEmpty
                      ? 'OEM background startup page'
                      : status.text('manufacturer'),
                  onTap: () => _open('autostart'),
                ),
              _ActionRow(
                icon: Broken.setting,
                label: isIOS ? 'Open iOS Settings' : 'App system settings',
                detail: isIOS
                    ? 'Notifications, background app refresh and data'
                    : 'Battery, data and notification controls',
                onTap: () => _open('app'),
              ),
              _ActionRow(
                icon: Broken.refresh,
                label: 'Refresh status',
                detail: _background.lastError ?? 'Check the current state',
                onTap: () => _background.refreshStatus(),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            isIOS
                ? 'If alerts never arrive, check Settings → Notifications → '
                      'Kelivo, then reopen Handoff so the stream reconnects.'
                : 'If Android still force-stops the app, reopen Handoff once. '
                      'The next sync restarts the service automatically.',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _Intro extends StatelessWidget {
  const _Intro({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          letterSpacing: 1.1,
          fontWeight: AppFontWeights.semibold,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.32),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 46,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.good,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool good;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 13.5, color: scheme.onSurface),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: AppFontWeights.semibold,
              color: good ? const Color(0xFF22C55E) : scheme.error,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.detail,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
        child: Row(
          children: [
            Icon(icon, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(fontSize: 13.5, color: scheme.onSurface),
                  ),
                  if (detail.trim().isNotEmpty)
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            Icon(
              Broken.arrow_right_2,
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}
