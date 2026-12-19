import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ssh_app/models/forward_rule.dart';
import 'package:ssh_app/theme/tokens.dart';

/// What the rule editor returns: the rule to save, or [delete] for an
/// existing rule the user removed.
typedef RuleEdit = ({ForwardRule rule, bool delete});

/// Adds or edits a local (`-L`) rule. [others] are the host's other rules,
/// so two never claim the same phone port. Returns null when cancelled.
Future<RuleEdit?> showForwardRuleSheet(
  BuildContext context, {
  ForwardRule? initial,
  List<ForwardRule> others = const [],
}) {
  return showModalBottomSheet<RuleEdit>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => _RuleSheet(initial: initial, others: others),
  );
}

class _RuleSheet extends StatefulWidget {
  const _RuleSheet({this.initial, required this.others});

  final ForwardRule? initial;
  final List<ForwardRule> others;

  @override
  State<_RuleSheet> createState() => _RuleSheetState();
}

class _RuleSheetState extends State<_RuleSheet> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _bind = TextEditingController(
    text: widget.initial?.bindPort.toString(),
  );
  late final _host = TextEditingController(
    text: widget.initial?.targetHost ?? ForwardRule.defaultTargetHost,
  );
  late final _target = TextEditingController(
    text: (widget.initial?.targetPort ?? 0) > 0
        ? widget.initial!.targetPort.toString()
        : '',
  );
  Map<String, String> _errors = const {};

  @override
  void dispose() {
    _name.dispose();
    _bind.dispose();
    _host.dispose();
    _target.dispose();
    super.dispose();
  }

  ForwardRule _rule() {
    final base =
        widget.initial ??
        ForwardRule.create(type: ForwardType.local, bindPort: 0);
    return base.copyWith(
      bindPort: int.tryParse(_bind.text.trim()) ?? 0,
      targetHost: _host.text.trim(),
      targetPort: int.tryParse(_target.text.trim()) ?? 0,
      name: _name.text.trim(),
    );
  }

  void _save() {
    final rule = _rule();
    final errors = rule.validate(others: widget.others);
    if (errors.isNotEmpty) {
      setState(() => _errors = errors);
      return;
    }
    Navigator.of(context).pop((rule: rule, delete: false));
  }

  @override
  Widget build(BuildContext context) {
    final digits = [FilteringTextInputFormatter.digitsOnly];
    final initial = widget.initial;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              initial == null ? 'New local forward' : 'Edit local forward',
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Opening 127.0.0.1:<local port> on this phone reaches the '
              'remote host and port through the server (ssh -L).',
              style: TextStyle(fontSize: 13, color: AppColors.muted),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('forward-name'),
              controller: _name,
              decoration: const InputDecoration(
                labelText: 'Name (optional)',
                hintText: 'For example: Web app',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('forward-bind'),
              controller: _bind,
              keyboardType: TextInputType.number,
              inputFormatters: digits,
              decoration: InputDecoration(
                labelText: 'Local port (on this phone)',
                hintText: '8080',
                errorText: _errors['bindPort'],
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    key: const ValueKey('forward-host'),
                    controller: _host,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      labelText: 'Remote host',
                      errorText: _errors['targetHost'],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: TextField(
                    key: const ValueKey('forward-target'),
                    controller: _target,
                    keyboardType: TextInputType.number,
                    inputFormatters: digits,
                    decoration: InputDecoration(
                      labelText: 'Remote port',
                      hintText: '3000',
                      errorText: _errors['targetPort'],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'As the server sees it: 127.0.0.1 is the server itself.',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                if (initial != null)
                  TextButton.icon(
                    key: const ValueKey('forward-delete'),
                    onPressed: () =>
                        Navigator.of(context)
                            .pop((rule: initial, delete: true)),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.error,
                    ),
                  ),
                const Spacer(),
                FilledButton(
                  key: const ValueKey('forward-save'),
                  onPressed: _save,
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
