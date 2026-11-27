import 'package:flutter/material.dart';

import '../models/openhands_models.dart';

class HandoffStatusStyle {
  const HandoffStatusStyle({
    required this.label,
    required this.color,
    required this.description,
  });

  final String label;
  final Color color;
  final String description;
}

const handoffRunningColor = Color(0xFF22C55E);
const handoffFinishedColor = Color(0xFF3B82F6);
const handoffStartingColor = Color(0xFFF59E0B);
const handoffPausedColor = Color(0xFFF97316);
const handoffErrorColor = Color(0xFFEF4444);

HandoffStatusStyle handoffStatusFor(
  OpenHandsConversation conversation, {
  Color? idleColor,
}) {
  if (conversation.hasError) {
    return const HandoffStatusStyle(
      label: 'Error',
      color: handoffErrorColor,
      description: 'The agent stopped on an error. Open the conversation to read it.',
    );
  }
  if (conversation.isRunning) {
    return const HandoffStatusStyle(
      label: 'Working',
      color: handoffRunningColor,
      description: 'The agent is running right now.',
    );
  }
  if (conversation.isStarting) {
    return const HandoffStatusStyle(
      label: 'Starting',
      color: handoffStartingColor,
      description: 'The sandbox is waking up.',
    );
  }
  if (conversation.isPaused) {
    return const HandoffStatusStyle(
      label: 'Paused',
      color: handoffPausedColor,
      description: 'The sandbox is asleep. Open the conversation to wake it.',
    );
  }
  if (conversation.isFinished) {
    return const HandoffStatusStyle(
      label: 'Finished',
      color: handoffFinishedColor,
      description: 'The agent completed its last turn successfully.',
    );
  }
  return HandoffStatusStyle(
    label: 'Idle',
    color: idleColor ?? const Color(0xFF9CA3AF),
    description: 'No turn is running. Send a message to start the agent.',
  );
}

List<HandoffStatusStyle> get handoffStatusLegend => const [
  HandoffStatusStyle(
    label: 'Working',
    color: handoffRunningColor,
    description: 'The agent is running right now.',
  ),
  HandoffStatusStyle(
    label: 'Finished',
    color: handoffFinishedColor,
    description: 'The last turn completed without an error.',
  ),
  HandoffStatusStyle(
    label: 'Starting',
    color: handoffStartingColor,
    description: 'The sandbox is waking up.',
  ),
  HandoffStatusStyle(
    label: 'Paused',
    color: handoffPausedColor,
    description: 'The sandbox is asleep and will wake when you open it.',
  ),
  HandoffStatusStyle(
    label: 'Error',
    color: handoffErrorColor,
    description: 'The last turn stopped on an error.',
  ),
  HandoffStatusStyle(
    label: 'Idle',
    color: Color(0xFF9CA3AF),
    description: 'No turn is running.',
  ),
];
