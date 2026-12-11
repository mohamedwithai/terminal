import 'package:flutter/material.dart';
import 'package:ssh_app/services/autocomplete/history.dart';
import 'package:ssh_app/theme/tokens.dart';

/// The commands run on this host, newest first, to put back at the prompt
/// (without Enter). Returns the chosen command, or null.
Future<String?> showHistorySheet(
  BuildContext context,
  List<HistoryEntry> entries,
) {
  final sorted = [...entries]..sort((a, b) => b.lastUsed.compareTo(a.lastUsed));
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Row(
              children: [
                Icon(Icons.history, color: AppColors.accent),
                SizedBox(width: 10),
                Text(
                  'Command history',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          Expanded(
            child: sorted.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'No commands yet. Commands you run on this host '
                        'appear here.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.muted),
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: scroll,
                    itemCount: sorted.length,
                    itemBuilder: (context, i) {
                      final entry = sorted[i];
                      return ListTile(
                        key: ValueKey('history-${entry.command}'),
                        dense: true,
                        title: Text(
                          entry.command,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontFamily: AppFonts.mono),
                        ),
                        trailing: entry.count > 1
                            ? Text(
                                '×${entry.count}',
                                style: const TextStyle(color: AppColors.muted),
                              )
                            : null,
                        onTap: () => Navigator.of(context).pop(entry.command),
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  );
}
