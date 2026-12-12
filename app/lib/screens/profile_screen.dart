import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/session.dart';
import '../widgets/fancy.dart';

/// First-time setup (and later editing): name, gender, birth year, languages.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, this.popOnDone = false});
  final bool popOnDone;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _name = TextEditingController();
  String? _gender;
  int? _birthYear;
  final List<String> _langs = [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final me = context.read<Session>().me;
    if (me != null) {
      _name.text = me.displayName;
      _gender = me.gender.isEmpty ? null : me.gender;
      _birthYear = me.birthYear > 0 ? me.birthYear : null;
      _langs.addAll(me.languages);
    }
  }

  bool get _ready =>
      _name.text.trim().isNotEmpty &&
      _gender != null &&
      _birthYear != null &&
      _langs.isNotEmpty;

  Future<void> _save() async {
    final i18n = context.read<I18n>();
    final session = context.read<Session>();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (!_ready) return;
    setState(() => _busy = true);
    try {
      await session.saveProfile(
        name: _name.text.trim(),
        gender: _gender!,
        birthYear: _birthYear!,
        languages: _langs,
        uiLanguage: i18n.lang ?? 'en',
      );
      if (widget.popOnDone) nav.pop();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    final thisYear = DateTime.now().year;
    final name = _name.text.trim();

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: Text(i18n.t('profile_title'))),
      body: AuroraBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                children: [
                  Center(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: GradientAvatar(
                        key: ValueKey(name.isEmpty ? '' : name[0]),
                        name: name,
                        size: 104,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  GlassCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SectionLabel(i18n.t('display_name')),
                        TextField(
                          controller: _name,
                          maxLength: 30,
                          style: text.titleMedium,
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.person_rounded),
                            counterText: '',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 20),
                        SectionLabel(i18n.t('gender')),
                        Row(
                          children: [
                            for (final (g, icon) in [
                              ('male', Icons.male_rounded),
                              ('female', Icons.female_rounded),
                              ('other', Icons.transgender_rounded),
                            ]) ...[
                              Expanded(
                                child: ChoiceTile(
                                  label: i18n.t('gender_$g'),
                                  icon: icon,
                                  selected: _gender == g,
                                  onTap: () => setState(() => _gender = g),
                                ),
                              ),
                              if (g != 'other') const SizedBox(width: 10),
                            ],
                          ],
                        ),
                        const SizedBox(height: 20),
                        SectionLabel(i18n.t('birth_year')),
                        DropdownButtonFormField<int>(
                          initialValue: _birthYear,
                          borderRadius: BorderRadius.circular(16),
                          menuMaxHeight: 320,
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.cake_rounded),
                            helperText: i18n.t('age_error'),
                            helperMaxLines: 2,
                          ),
                          items: [
                            for (var y = thisYear - 18; y >= thisYear - 80; y--)
                              DropdownMenuItem(value: y, child: Text('$y')),
                          ],
                          onChanged: (v) => setState(() => _birthYear = v),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  GlassCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SectionLabel(i18n.t('languages_you_speak')),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final l in i18n.talkLanguages)
                              FilterChip(
                                label: Text(l.native),
                                selected: _langs.contains(l.code),
                                onSelected: (on) => setState(() {
                                  if (on && _langs.length < 5) {
                                    _langs.add(l.code);
                                  } else {
                                    _langs.remove(l.code);
                                  }
                                }),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),
                  GradientButton(
                    label: i18n.t('save'),
                    icon: Icons.check_rounded,
                    loading: _busy,
                    onPressed: _ready ? _save : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
