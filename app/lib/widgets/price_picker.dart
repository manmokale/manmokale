import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// "Charge to view": Free or one of the allowed prices, for the next photo
/// or video.
class PricePicker extends StatelessWidget {
  const PricePicker({
    super.key,
    required this.title,
    required this.freeLabel,
    required this.prices,
    required this.format,
    required this.value,
    required this.onChanged,
    this.hint,
    this.showFree = true,
    this.lock = true,
  });

  /// Offer Free (0) first; mark prices with a lock.
  final bool showFree, lock;
  final String title, freeLabel;
  final String? hint;
  final List<int> prices;
  final String Function(int) format;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in [if (showFree) 0, ...prices])
              ChoiceChip(
                label: Text(
                  p == 0 ? freeLabel : (lock ? '🔒 ${format(p)}' : format(p)),
                ),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                selected: value == p,
                onSelected: (_) => onChanged(p),
              ),
          ],
        ),
        if (hint != null) ...[
          const SizedBox(height: 6),
          Text(
            hint!,
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
        ],
        const Divider(height: 24),
      ],
    ),
  );
}
