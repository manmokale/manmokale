import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import 'chat_screen.dart';

/// Friend requests and the friends list (most recent chat first).
class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key});

  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen> {
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<FriendsService>().refresh();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  Future<void> _act(Future<void> Function() f) async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await f();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final fs = context.watch<FriendsService>();
    final me = context.read<Session>().me!.id;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: Text(i18n.t('friends_title'))),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            if (fs.incoming.isNotEmpty) ...[
              _section(i18n.t('friend_requests'), text),
              for (final p in fs.incoming)
                Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  elevation: 0,
                  color: AppColors.violet.withValues(alpha: 0.07),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        GradientAvatar(
                          name: p.name,
                          size: 48,
                          imageUrl: p.avatarUrl,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                p.name,
                                style: text.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                i18n.t('wants_friend'),
                                style: text.bodySmall?.copyWith(
                                  color: AppColors.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: i18n.t('decline'),
                          onPressed: () => _act(() => fs.remove(p.id)),
                          icon: const Icon(Icons.close_rounded),
                        ),
                        FilledButton(
                          onPressed: () => _act(() => fs.accept(p.id)),
                          child: Text(i18n.t('accept')),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 8),
            ],
            if (fs.friends.isNotEmpty) _section(i18n.t('friends_title'), text),
            for (final f in fs.friends)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 4,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ChatScreen(friendId: f.person.id),
                  ),
                ),
                leading: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    GradientAvatar(
                      name: f.person.name,
                      size: 52,
                      imageUrl: f.person.avatarUrl,
                    ),
                    if (f.online)
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: AppColors.mint,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                        ),
                      ),
                  ],
                ),
                title: Text(
                  f.person.name,
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: Text(
                  f.last == null
                      ? i18n.t('say_hi', {'name': f.person.name})
                      : '${f.last!.from == me ? '✓ ' : ''}${f.last!.body}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: f.unread > 0 ? AppColors.ink : AppColors.muted,
                    fontWeight: f.unread > 0
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
                trailing: f.unread > 0
                    ? Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          gradient: AppColors.brand,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${f.unread}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      )
                    : null,
              ),
            if (fs.outgoing.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final p in fs.outgoing)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: Opacity(
                    opacity: 0.6,
                    child: GradientAvatar(
                      name: p.name,
                      size: 44,
                      imageUrl: p.avatarUrl,
                    ),
                  ),
                  title: Text(p.name),
                  subtitle: Text(
                    i18n.t('request_pending'),
                    style: const TextStyle(color: AppColors.muted),
                  ),
                  trailing: IconButton(
                    tooltip: i18n.t('cancel'),
                    onPressed: () => _act(() => fs.remove(p.id)),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
            ],
            if (fs.loaded &&
                fs.friends.isEmpty &&
                fs.incoming.isEmpty &&
                fs.outgoing.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 80, 24, 24),
                child: Column(
                  children: [
                    Icon(
                      Icons.people_alt_rounded,
                      size: 64,
                      color: AppColors.violet.withValues(alpha: 0.5),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      i18n.t('no_friends'),
                      textAlign: TextAlign.center,
                      style: text.bodyLarge?.copyWith(color: AppColors.muted),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title, TextTheme text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
    child: Text(
      title,
      style: text.titleSmall?.copyWith(
        color: AppColors.muted,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}
