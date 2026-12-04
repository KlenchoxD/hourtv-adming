import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../services/storage_service.dart';
import 'hourtv_settings_kit.dart';
import 'hourtv_settings_update_page.dart';

class HourTvSettingsPage extends StatefulWidget {
  const HourTvSettingsPage({super.key, this.title = 'Configuración'});
  final String title;

  @override
  State<HourTvSettingsPage> createState() => _HourTvSettingsPageState();
}

class _HourTvSettingsPageState extends State<HourTvSettingsPage> {
  late bool wifiOnly;
  String? version;

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) {
        setState(() => version = '${info.version} (${info.buildNumber})');
      }
    });
    wifiOnly =
        StorageService.getSetting('wifiOnly', defaultValue: false) == true;
  }

  @override
  Widget build(BuildContext context) {
    return HourTvSettingsScaffold(
      title: widget.title,
      children: [
        // En la web no hay APK que instalar: se actualiza sola.
        if (!kIsWeb) ...[
          const SettingsSectionLabel('Actualizaciones'),
          SettingsChoiceRow(
            icon: Icons.system_update_rounded,
            title: 'Buscar actualizaciones',
            subtitle: 'Descarga e instala nuevas versiones desde GitHub',
            autofocus: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const HourTvUpdatePage()),
            ),
          ),
        ],
        const SettingsSectionLabel('Catálogo y datos'),
        SettingsToggleRow(
          icon: Icons.wifi_rounded,
          title: 'Solo por Wi‑Fi',
          subtitle: 'Evitar cargas usando datos móviles',
          value: wifiOnly,
          onChanged: (value) {
            setState(() => wifiOnly = value);
            StorageService.saveSetting('wifiOnly', value);
          },
        ),
        const SettingsSectionLabel('HourTV'),
        // Antes decia solo un eslogan y no se podia tocar, o sea parecia una
        // fila rota. Ahora muestra el dato util: la version instalada.
        SettingsInfoRow(
          icon: Icons.info_outline_rounded,
          title: 'Acerca de',
          subtitle: 'HourTV · versión ${version ?? '…'}',
        ),
      ],
    );
  }
}
