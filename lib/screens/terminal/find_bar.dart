import 'package:flutter/material.dart';
import 'package:ssh_app/theme/tokens.dart';

/// The search field shown above the terminal: query, "3 of 12", previous,
/// next and close. The terminal screen does the searching.
class FindBar extends StatefulWidget {
  const FindBar({
    super.key,
    required this.onChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
    required this.current,
    required this.total,
  });

  final ValueChanged<String> onChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;

  /// The selected match, from 1; 0 when there is none.
  final int current;
  final int total;

  @override
  State<FindBar> createState() => _FindBarState();
}

class _FindBarState extends State<FindBar> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasQuery = _controller.text.trim().isNotEmpty;
    return Container(
      key: const ValueKey('find-bar'),
      height: 48,
      padding: const EdgeInsets.only(left: 12, right: 4),
      decoration: const BoxDecoration(
        color: AppColors.bar,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          const Icon(Icons.search, size: 20, color: AppColors.muted),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              key: const ValueKey('find-field'),
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                hintText: 'Find in output',
                border: InputBorder.none,
                isDense: true,
                filled: false,
              ),
              onChanged: (value) {
                setState(() {});
                widget.onChanged(value);
              },
              onSubmitted: (_) => widget.onNext(),
            ),
          ),
          if (hasQuery)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                widget.total == 0
                    ? 'No matches'
                    : '${widget.current} of ${widget.total}',
                key: const ValueKey('find-count'),
                style: const TextStyle(color: AppColors.muted),
              ),
            ),
          IconButton(
            key: const ValueKey('find-previous'),
            tooltip: 'Previous match',
            icon: const Icon(Icons.keyboard_arrow_up),
            onPressed: widget.total == 0 ? null : widget.onPrevious,
          ),
          IconButton(
            key: const ValueKey('find-next'),
            tooltip: 'Next match',
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: widget.total == 0 ? null : widget.onNext,
          ),
          IconButton(
            key: const ValueKey('find-close'),
            tooltip: 'Close search',
            icon: const Icon(Icons.close),
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }
}
