import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/top_bar.dart';
import 'chat_screen.dart';

/// Friend requests and the friends list (most recent chat first).
class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key});

  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen> {
  /// Wide screens: the chat open beside the list.
  String? _selected;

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

    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= kWideLayout;
    final selected = wide && fs.friend(_selected ?? '') != null
        ? _selected
        : null;

    final list = RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: wide
            ? const EdgeInsets.fromLTRB(16, 4, 16, 24)
            : const EdgeInsets.fromLTRB(0, 8, 0, 24),
        children: [
          if (fs.loaded)
            Card(
              margin: const EdgeInsets.only(bottom: 12, top: 4),
              elevation: 0,
              color: fs.callsOpen
                  ? AppColors.mint.withValues(alpha: 0.12)
                  : AppColors.violet.withValues(alpha: 0.06),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
              child: SwitchListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
                secondary: Icon(
                  fs.callsOpen
                      ? Icons.phone_in_talk_rounded
                      : Icons.phone_disabled_rounded,
                  color: fs.callsOpen ? AppColors.mint : AppColors.muted,
                ),
                title: Text(
                  i18n.t('friend_calls'),
                  style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  i18n.t('friend_calls_hint'),
                  style: text.bodySmall?.copyWith(color: AppColors.muted),
                ),
                value: fs.callsOpen,
                onChanged: (v) => _act(() => fs.setCallsOpen(v)),
              ),
            ),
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
              selected: f.person.id == selected,
              selectedTileColor: AppColors.violet.withValues(alpha: 0.14),
              onTap: () => wide
                  ? setState(() => _selected = f.person.id)
                  : Navigator.of(context).push(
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
                style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              subtitle: Text.rich(
                TextSpan(
                  children: [
                    if (f.last != null && f.last!.from == me)
                      const WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(
                            Icons.done_rounded,
                            size: 15,
                            color: AppColors.muted,
                          ),
                        ),
                      ),
                    TextSpan(
                      text: f.last == null
                          ? i18n.t('say_hi', {'name': f.person.name})
                          : f.last!.body,
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: f.unread > 0 ? AppColors.ink : AppColors.muted,
                  fontWeight: f.unread > 0 ? FontWeight.w600 : FontWeight.w400,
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
    );

    if (!wide) {
      // Phones: the list; mid-size screens: the list, centred.
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: Frame(maxWidth: kColumnWidth, child: list),
      );
    }

    // Desktop: list on the left, the open chat on the right.
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Frame(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: kSideWidth,
                child: _GlassPane(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 16, 4),
                        child: Text(
                          i18n.t('friends_title'),
                          style: text.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Expanded(child: list),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: _ChatPane(
                  child: selected == null
                      ? _EmptyPane(text: text, hint: i18n.t('pick_chat'))
                      : ChatScreen(
                          key: ValueKey(selected),
                          friendId: selected,
                          onClose: () => setState(() => _selected = null),
                        ),
                ),
              ),
            ],
          ),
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

/// Frosted panel, like the cards on Home.
class _GlassPane extends StatelessWidget {
  const _GlassPane({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(24),
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.8)),
        ),
        child: child,
      ),
    ),
  );
}

/// The chat side: a soft brand tint instead of a white sheet.
class _ChatPane extends StatelessWidget {
  const _ChatPane({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(24),
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFEFF5), Color(0xFFF6F0FF), Color(0xFFEFEAFF)],
        ),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.violet.withValues(alpha: 0.10)),
      ),
      child: child,
    ),
  );
}

class _EmptyPane extends StatelessWidget {
  const _EmptyPane({required this.text, required this.hint});
  final TextTheme text;
  final String hint;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 112,
          height: 112,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: AppColors.brand,
            boxShadow: [
              BoxShadow(
                color: AppColors.violet.withValues(alpha: 0.3),
                blurRadius: 30,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: const Icon(Icons.forum_rounded, size: 52, color: Colors.white),
        ),
        const SizedBox(height: 22),
        Text(
          hint,
          style: text.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: AppColors.ink,
          ),
        ),
      ],
    ),
  );
}
