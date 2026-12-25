import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/session.dart';
import '../services/topics.dart';
import '../theme.dart';
import 'fancy.dart';

String topicLabel(I18n i18n, Topic t) =>
    [if (t.emoji.isNotEmpty) t.emoji, i18n.t('topic_${t.id}')].join(' ');

/// A person's topics as small chips; the ones in [shared] stand out.
class TopicChips extends StatelessWidget {
  const TopicChips({
    super.key,
    required this.ids,
    this.shared = const {},
    this.center = false,
  });
  final List<String> ids;
  final Set<String> shared;
  final bool center;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    return ValueListenableBuilder<TopicCatalog>(
      valueListenable: Topics.catalog,
      builder: (context, catalog, _) {
        final list = catalog.known(ids);
        if (list.isEmpty) return const SizedBox.shrink();
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: center ? WrapAlignment.center : WrapAlignment.start,
          children: [
            for (final t in list)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: shared.contains(t.id)
                      ? AppColors.rose.withValues(alpha: 0.14)
                      : Colors.white.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: shared.contains(t.id)
                        ? AppColors.rose
                        : AppColors.violet.withValues(alpha: 0.15),
                  ),
                ),
                child: Text(
                  topicLabel(i18n, t),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: shared.contains(t.id)
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Lets me pick up to the allowed number of topics, then saves them.
Future<void> showTopicsSheet(BuildContext context) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  builder: (_) => const _TopicsSheet(),
);

class _TopicsSheet extends StatefulWidget {
  const _TopicsSheet();

  @override
  State<_TopicsSheet> createState() => _TopicsSheetState();
}

class _TopicsSheetState extends State<_TopicsSheet> {
  late final Set<String> _picked = {
    ...context.read<Session>().me?.topics ?? const [],
  };
  bool _saving = false;

  Future<void> _save() async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final catalog = Topics.catalog.value;
    setState(() => _saving = true);
    try {
      // Keep the catalogue's order; drop any no longer on offer.
      await context.read<Session>().saveTopics([
        for (final t in catalog.list)
          if (_picked.contains(t.id)) t.id,
      ]);
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('topics_saved'))));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return ValueListenableBuilder<TopicCatalog>(
      valueListenable: Topics.catalog,
      builder: (context, catalog, _) {
        final full = _picked.length >= catalog.max;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  i18n.t('topics_title'),
                  style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  i18n.t('topics_hint', {'max': catalog.max}),
                  style: text.bodyMedium?.copyWith(color: AppColors.muted),
                ),
                const SizedBox(height: 16),
                Flexible(
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final t in catalog.list)
                          FilterChip(
                            label: Text(topicLabel(i18n, t)),
                            selected: _picked.contains(t.id),
                            showCheckmark: false,
                            onSelected: (on) {
                              if (on && full) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      i18n.t('topics_max', {
                                        'max': catalog.max,
                                      }),
                                    ),
                                  ),
                                );
                                return;
                              }
                              setState(
                                () => on
                                    ? _picked.add(t.id)
                                    : _picked.remove(t.id),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '${_picked.length} / ${catalog.max}',
                  textAlign: TextAlign.center,
                  style: text.labelLarge?.copyWith(color: AppColors.muted),
                ),
                const SizedBox(height: 12),
                GradientButton(
                  label: i18n.t('save'),
                  icon: Icons.check_rounded,
                  loading: _saving,
                  onPressed: _saving ? null : _save,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// My topics on the Profile tab, with a button to change them.
class MyTopicsCard extends StatelessWidget {
  const MyTopicsCard({super.key});

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final me = context.watch<Session>().me!;
    final text = Theme.of(context).textTheme;
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  i18n.t('topics_title'),
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => showTopicsSheet(context),
                icon: const Icon(Icons.edit_rounded, size: 18),
                label: Text(
                  i18n.t(me.topics.isEmpty ? 'pick_topics' : 'edit_topics'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (me.topics.isEmpty)
            Text(
              i18n.t('topics_prompt'),
              style: text.bodyMedium?.copyWith(color: AppColors.muted),
            )
          else
            TopicChips(ids: me.topics),
        ],
      ),
    );
  }
}

/// On Home when I haven't picked topics: asks me to, so we can suggest people.
class TopicsPrompt extends StatelessWidget {
  const TopicsPrompt({super.key});

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: GlassCard(
        padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
        child: Row(
          children: [
            const Text('💬', style: TextStyle(fontSize: 28)),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                i18n.t('topics_prompt'),
                style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => showTopicsSheet(context),
              child: Text(i18n.t('pick_topics')),
            ),
          ],
        ),
      ),
    );
  }
}
