import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import 'crop_screen.dart';

/// First-time setup (and later editing): name, gender, birth year, languages.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, this.popOnDone = false, this.tab = false});
  final bool popOnDone;

  /// Shown as the Profile tab of the bottom bar (editing, not first setup).
  final bool tab;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _name = TextEditingController();
  String? _gender;
  int? _birthYear;
  final List<String> _langs = [];
  bool _busy = false;
  bool _photoBusy = false;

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

  Future<void> _pickPhoto() async {
    final i18n = context.read<I18n>();
    final session = context.read<Session>();
    final messenger = ScaffoldMessenger.of(context);
    final hasPhoto = (session.me?.avatarUrl ?? '').isNotEmpty;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: Text(i18n.t(hasPhoto ? 'change_photo' : 'add_photo')),
              onTap: () => Navigator.pop(ctx, 'pick'),
            ),
            if (hasPhoto)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: Text(i18n.t('remove_photo')),
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    try {
      if (choice == 'remove') {
        setState(() => _photoBusy = true);
        await session.removeAvatar();
        return;
      }
      // Big enough to zoom in on a face; the crop step outputs 512 px.
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 90,
      );
      if (file == null) return;
      final picked = await file.readAsBytes();
      if (!mounted) return;
      final cropped = await Navigator.of(context).push<Uint8List>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => CropScreen(bytes: picked),
        ),
      );
      if (cropped == null) return;
      setState(() => _photoBusy = true);
      await session.uploadAvatar(cropped, 'avatar.png');
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('photo_updated'))));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _photoBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final avatarUrl = context.watch<Session>().me?.avatarUrl;
    final text = Theme.of(context).textTheme;
    final thisYear = DateTime.now().year;
    final name = _name.text.trim();

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text(
          i18n.t(
            widget.popOnDone || widget.tab ? 'my_profile' : 'profile_title',
          ),
        ),
      ),
      body: AuroraBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                children: [
                  Center(
                    child: GestureDetector(
                      onTap: _photoBusy ? null : _pickPhoto,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          GradientAvatar(
                            name: name,
                            size: 112,
                            imageUrl: avatarUrl,
                          ),
                          if (_photoBusy)
                            const Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.black38,
                                ),
                                child: Center(
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          Positioned(
                            right: -2,
                            bottom: -2,
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: const LinearGradient(
                                  colors: [AppColors.rose, AppColors.violet],
                                ),
                                border: Border.all(
                                  color: Colors.white,
                                  width: 3,
                                ),
                              ),
                              child: const Icon(
                                Icons.photo_camera_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: _photoBusy ? null : _pickPhoto,
                      child: Text(
                        i18n.t(
                          (avatarUrl ?? '').isEmpty
                              ? 'add_photo'
                              : 'change_photo',
                        ),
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
