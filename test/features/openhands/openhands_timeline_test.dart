import 'package:Kelivo/features/openhands/models/openhands_models.dart';
import 'package:Kelivo/features/openhands/providers/openhands_provider.dart';
import 'package:flutter_test/flutter_test.dart';

OpenHandsEvent _event(Map<String, dynamic> json) =>
    OpenHandsEvent.fromJson(json);

void main() {
  group('timeline mapping', () {
    late OpenHandsProvider provider;

    setUp(() {
      provider = OpenHandsProvider();
    });

    tearDown(() {
      provider.dispose();
    });

    test('think actions become thinking rows and skip their observation', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'think-1',
          'kind': 'ActionEvent',
          'source': 'agent',
          'tool_call_id': 'call-think',
          'action': {
            'kind': 'ThinkAction',
            'thought': 'I should inspect the repository first.',
          },
        }),
        _event({
          'id': 'obs-think',
          'kind': 'ObservationEvent',
          'source': 'environment',
          'action_id': 'think-1',
          'tool_call_id': 'call-think',
          'observation': {
            'content': [
              {'type': 'text', 'text': 'ok'},
            ],
          },
        }),
      ]);

      expect(items, hasLength(1));
      expect(items.single.kind, HandoffItemKind.thinking);
      expect(items.single.text, contains('inspect the repository'));
    });

    test('action reasoning and observations stay attached to the tool row', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'action-1',
          'kind': 'ActionEvent',
          'source': 'agent',
          'tool_call_id': 'call-1',
          'reasoning_content': 'I will list the workspace.',
          'tool_name': 'terminal',
          'action': {'kind': 'ExecuteBashAction', 'command': 'ls -la'},
        }),
        _event({
          'id': 'obs-1',
          'kind': 'ObservationEvent',
          'source': 'environment',
          'action_id': 'action-1',
          'tool_call_id': 'call-1',
          'observation': {
            'content': [
              {'type': 'text', 'text': 'README.md\nlib'},
            ],
          },
        }),
      ]);

      expect(items.map((item) => item.kind), [
        HandoffItemKind.thinking,
        HandoffItemKind.action,
      ]);
      expect(items.first.text, 'I will list the workspace.');
      expect(items.last.running, isFalse);
      expect(items.last.result, contains('README.md'));
    });

    test('action thoughts stay visible as assistant messages', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'action-thought',
          'kind': 'ActionEvent',
          'source': 'agent',
          'tool_call_id': 'call-thought',
          'thought': [
            {'type': 'text', 'text': 'Let me check the project layout first.'},
          ],
          'reasoning_content': 'The user wants the source tree.',
          'tool_name': 'terminal',
          'action': {'kind': 'ExecuteBashAction', 'command': 'find lib'},
        }),
        _event({
          'id': 'obs-thought',
          'kind': 'ObservationEvent',
          'source': 'environment',
          'action_id': 'action-thought',
          'tool_call_id': 'call-thought',
          'observation': {
            'content': [
              {'type': 'text', 'text': 'lib/features'},
            ],
          },
        }),
      ]);

      expect(items.map((item) => item.kind), [
        HandoffItemKind.assistant,
        HandoffItemKind.thinking,
        HandoffItemKind.action,
      ]);
      expect(items.first.text, 'Let me check the project layout first.');
      expect(items[1].text, 'The user wants the source tree.');
    });

    test('action thoughts stay visible when they match reasoning content', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'action-same',
          'kind': 'ActionEvent',
          'source': 'agent',
          'tool_call_id': 'call-same',
          'thought': [
            {'type': 'text', 'text': 'I will check the tests.'},
          ],
          'reasoning_content': 'I will check the tests.',
          'tool_name': 'terminal',
          'action': {'kind': 'ExecuteBashAction', 'command': 'flutter test'},
        }),
        _event({
          'id': 'obs-same',
          'kind': 'ObservationEvent',
          'source': 'environment',
          'action_id': 'action-same',
          'tool_call_id': 'call-same',
          'observation': {
            'content': [
              {'type': 'text', 'text': 'ok'},
            ],
          },
        }),
      ]);

      expect(items.map((item) => item.kind), [
        HandoffItemKind.assistant,
        HandoffItemKind.action,
      ]);
      expect(items.first.text, 'I will check the tests.');
      expect(items.last.running, isFalse);
    });

    test('assistant messages remain between tool calls', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'message-a',
          'kind': 'MessageEvent',
          'source': 'agent',
          'llm_message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'I will run the tests first.'},
            ],
          },
        }),
        _event({
          'id': 'action-a',
          'kind': 'ActionEvent',
          'source': 'agent',
          'tool_call_id': 'call-a',
          'tool_name': 'terminal',
          'action': {'kind': 'ExecuteBashAction', 'command': 'flutter test'},
        }),
        _event({
          'id': 'obs-a',
          'kind': 'ObservationEvent',
          'source': 'environment',
          'action_id': 'action-a',
          'tool_call_id': 'call-a',
          'observation': {
            'content': [
              {'type': 'text', 'text': 'ok'},
            ],
          },
        }),
        _event({
          'id': 'message-b',
          'kind': 'MessageEvent',
          'source': 'agent',
          'llm_message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'The tests pass.'},
            ],
          },
        }),
      ]);

      expect(
        items
            .where((item) => item.kind == HandoffItemKind.assistant)
            .map((item) => item.text),
        ['I will run the tests first.', 'The tests pass.'],
      );
    });

    test('finish actions render the final answer outside the tool list', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'finish-1',
          'kind': 'ActionEvent',
          'source': 'agent',
          'tool_call_id': 'call-finish',
          'reasoning_content': 'The task is complete.',
          'action': {'kind': 'FinishAction', 'message': 'Everything is done.'},
        }),
        _event({
          'id': 'obs-finish',
          'kind': 'ObservationEvent',
          'source': 'environment',
          'action_id': 'finish-1',
          'tool_call_id': 'call-finish',
          'observation': {
            'content': [
              {'type': 'text', 'text': 'finished'},
            ],
          },
        }),
      ]);

      expect(items.map((item) => item.kind), [
        HandoffItemKind.thinking,
        HandoffItemKind.assistant,
      ]);
      expect(items.last.text, 'Everything is done.');
    });

    test('task tracker actions expose their todo list', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'task-1',
          'kind': 'ActionEvent',
          'source': 'agent',
          'tool_call_id': 'call-task',
          'tool_name': 'task_tracker',
          'action': {
            'kind': 'TaskTrackerAction',
            'command': 'plan',
            'task_list': [
              {'title': 'Inspect screens', 'notes': '', 'status': 'done'},
              {
                'title': 'Port player',
                'notes': 'Use the new queue',
                'status': 'in_progress',
              },
              {'title': 'Polish lyrics', 'notes': '', 'status': 'todo'},
            ],
          },
        }),
        _event({
          'id': 'obs-task',
          'kind': 'ObservationEvent',
          'source': 'environment',
          'action_id': 'task-1',
          'tool_call_id': 'call-task',
          'observation': {
            'content': [
              {'type': 'text', 'text': 'ok'},
            ],
          },
        }),
      ]);

      expect(items, hasLength(1));
      expect(items.single.kind, HandoffItemKind.action);
      expect(items.single.toolName, 'task_tracker');
      expect(items.single.arguments['task_list'], hasLength(3));
      expect(items.single.running, isFalse);
    });

    test('ACP tool calls merge their started and completed events', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'acp-start',
          'kind': 'ACPToolCallEvent',
          'source': 'agent',
          'tool_call_id': 'call-acp',
          'title': 'Run tests',
          'status': 'in_progress',
          'tool_kind': 'execute',
          'raw_input': {'command': 'flutter test'},
        }),
        _event({
          'id': 'acp-done',
          'kind': 'ACPToolCallEvent',
          'source': 'agent',
          'tool_call_id': 'call-acp',
          'title': 'Run tests',
          'status': 'completed',
          'tool_kind': 'execute',
          'raw_input': {'command': 'flutter test'},
          'raw_output': 'All tests passed',
        }),
      ]);

      expect(items, hasLength(1));
      expect(items.single.kind, HandoffItemKind.action);
      expect(items.single.title, 'Run tests');
      expect(items.single.running, isFalse);
      expect(items.single.result, contains('All tests passed'));
    });

    test('hooks and rejections stay visible', () {
      final items = provider.debugMapEvents([
        _event({
          'id': 'hook-1',
          'kind': 'HookExecutionEvent',
          'source': 'hook',
          'hook_event_type': 'PreToolUse',
          'hook_command': './check.sh',
          'success': false,
          'blocked': true,
          'reason': 'Needs approval',
        }),
        _event({
          'id': 'reject-1',
          'kind': 'UserRejectObservation',
          'source': 'environment',
          'rejection_reason': 'Do not touch production',
        }),
      ]);

      expect(items.map((item) => item.kind), [
        HandoffItemKind.action,
        HandoffItemKind.notice,
      ]);
      expect(items.first.result, contains('Needs approval'));
      expect(items.last.text, contains('Do not touch production'));
    });

    test('inline think blocks are peeled out of assistant messages', () {
      const open = '\u003cthink\u003e';
      const close = '\u003c/think\u003e';
      final items = provider.debugMapEvents([
        _event({
          'id': 'message-1',
          'kind': 'MessageEvent',
          'source': 'agent',
          'llm_message': {
            'role': 'assistant',
            'content': [
              {
                'type': 'text',
                'text': '${open}hidden reasoning${close}Visible answer',
              },
            ],
          },
        }),
      ]);

      expect(items.map((item) => item.kind), [
        HandoffItemKind.thinking,
        HandoffItemKind.assistant,
      ]);
      expect(items.first.text, 'hidden reasoning');
      expect(items.last.text, 'Visible answer');
    });
  });

  group('queued prompts', () {
    test('queue can be edited, reordered and cleared', () async {
      final provider = OpenHandsProvider();
      addTearDown(provider.dispose);
      provider.debugSetActive(
        const OpenHandsConversation(
          id: 'conversation-1',
          title: 'Test',
          executionStatus: 'RUNNING',
        ),
      );

      expect(
        await provider.submitMessage('first'),
        OpenHandsSendOutcome.queued,
      );
      expect(
        await provider.submitMessage('second'),
        OpenHandsSendOutcome.queued,
      );
      expect(
        await provider.submitMessage('third'),
        OpenHandsSendOutcome.queued,
      );

      expect(provider.queuedPrompts.map((prompt) => prompt.text), [
        'first',
        'second',
        'third',
      ]);

      final second = provider.queuedPrompts[1];
      provider.updateQueuedPrompt(second.id, 'second edited');
      expect(provider.queuedPrompts[1].text, 'second edited');

      provider.moveQueuedPrompt(second.id, -1);
      expect(provider.queuedPrompts.first.text, 'second edited');

      provider.removeQueuedPrompt(second.id);
      expect(provider.queuedPrompts.map((prompt) => prompt.text), [
        'first',
        'third',
      ]);

      provider.clearQueuedPrompts();
      expect(provider.queuedPrompts, isEmpty);
    });
  });

  test('splitInlineThink ignores an unclosed block', () {
    const open = '\u003cthink\u003e';
    final split = splitInlineThink('${open}still streaming');
    expect(split.reasoning, isEmpty);
    expect(split.content, contains('still streaming'));
  });
}
