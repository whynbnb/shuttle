import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import 'common.dart';

const String shuttleRepositoryUrl = 'https://github.com/whynbnb/shuttle';
const String shuttleLicenseUrl = 'https://www.gnu.org/licenses/gpl-3.0.html';

Future<void> showShuttleAboutDialog(BuildContext context) {
  final wide = MediaQuery.sizeOf(context).width >= 600;
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: EdgeInsets.all(wide ? 32 : 20),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 470,
          maxHeight: MediaQuery.sizeOf(ctx).height * (wide ? 0.86 : 0.88),
        ),
        child: const _AboutContent(),
      ),
    ),
  );
}

class _AboutContent extends StatefulWidget {
  const _AboutContent();

  @override
  State<_AboutContent> createState() => _AboutContentState();
}

class _AboutContentState extends State<_AboutContent> {
  String? _version;

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      final version = info.version.trim();
      final build = info.buildNumber.trim();
      if (version.isEmpty) return;
      setState(() {
        _version = build.isEmpty ? version : '$version ($build)';
      });
    } catch (_) {
      // Version metadata is optional when the platform channel is missing.
    }
  }

  Future<void> _openUrl(String url) async {
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      showToast(context, AppLocalizations.of(context).linkOpenFailed(url));
    }
  }

  Future<void> _copyRepositoryLink() async {
    await Clipboard.setData(const ClipboardData(text: shuttleRepositoryUrl));
    if (!mounted) return;
    showToast(context, AppLocalizations.of(context).linkCopied);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 10, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.aboutTitle,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
        const Divider(),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(22),
                      child: Image.asset(
                        'assets/app_icon_source.png',
                        width: 88,
                        height: 88,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      l10n.appName,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      zh ? 'Shuttle' : '齐达',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (_version != null) ...[
                      const SizedBox(height: 10),
                      InfoPill(
                        text: l10n.versionLabel(_version!),
                        icon: Icons.tag_rounded,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  l10n.aboutDescription,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 18),
                Container(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.35,
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _AboutRow(
                        icon: Icons.code_rounded,
                        label: l10n.githubRepository,
                        value: shuttleRepositoryUrl,
                        trailing: Icons.open_in_new_rounded,
                        onTap: () => _openUrl(shuttleRepositoryUrl),
                      ),
                      const Divider(height: 1),
                      _AboutRow(
                        icon: Icons.gavel_rounded,
                        label: l10n.licenseLabel,
                        value: l10n.licenseValue,
                        trailing: Icons.open_in_new_rounded,
                        onTap: () => _openUrl(shuttleLicenseUrl),
                      ),
                      const Divider(height: 1),
                      _AboutRow(
                        icon: Icons.memory_rounded,
                        label: l10n.techStack,
                        value: l10n.techStackValue,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 18,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          l10n.aboutCredit,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurface,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 340;
              final copyButton = OutlinedButton.icon(
                onPressed: _copyRepositoryLink,
                icon: const Icon(Icons.copy_rounded, size: 17),
                label: Text(l10n.copyLink),
              );
              final openButton = FilledButton.icon(
                onPressed: () => _openUrl(shuttleRepositoryUrl),
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: Text(l10n.openRepository),
              );
              if (compact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [openButton, const SizedBox(height: 8), copyButton],
                );
              }
              return Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [copyButton, const SizedBox(width: 8), openButton],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _AboutRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final IconData? trailing;
  final VoidCallback? onTap;

  const _AboutRow({
    required this.icon,
    required this.label,
    required this.value,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 18, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                Icon(trailing, size: 17, color: scheme.onSurfaceVariant),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
