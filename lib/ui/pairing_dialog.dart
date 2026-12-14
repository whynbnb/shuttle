import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../l10n/app_localizations.dart';
import '../pairing.dart';
import '../state/app_state.dart';

Future<void> showPairingDialog(BuildContext context, AppState state) {
  return showDialog<void>(
    context: context,
    builder: (_) => _PairingDialog(state: state),
  );
}

class _PairingDialog extends StatefulWidget {
  final AppState state;
  const _PairingDialog({required this.state});

  @override
  State<_PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends State<_PairingDialog> {
  late List<String> _addresses;

  @override
  void initState() {
    super.initState();
    _addresses = widget.state.localAddresses;
  }

  Future<void> _scan() async {
    final l10n = AppLocalizations.of(context);
    final payload = await Navigator.of(context).push<PairingPayload>(
      MaterialPageRoute(builder: (_) => const _QrScanPage()),
    );
    if (!mounted || payload == null) return;
    var added = 0;
    for (final addr in payload.addresses) {
      final res = widget.state.addPeer(addressWithPort(addr, payload.port));
      if (res['ok'] == true) added++;
    }
    if (!mounted) return;
    if (added > 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.pairAdded(added))));
      Navigator.of(context).maybePop();
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.qrInvalid)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final payload = encodePairingPayload(
      addresses: _addresses,
      port: widget.state.discoveryPort,
      name: widget.state.deviceName,
      room: widget.state.room,
    );
    return AlertDialog(
      title: Text(l10n.pairDevices),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(l10n.qrHint, style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              if (_addresses.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(l10n.noLocalAddresses),
                )
              else
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SizedBox(
                    width: 220,
                    height: 220,
                    child: PrettyQrView.data(
                      data: payload,
                      errorCorrectLevel: QrErrorCorrectLevel.M,
                      decoration: const PrettyQrDecoration(
                        background: Colors.white,
                        shape: PrettyQrSmoothSymbol(color: Colors.black),
                      ),
                    ),
                  ),
                ),
              if (_addresses.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  _addresses
                      .map((a) => '$a:${widget.state.discoveryPort}')
                      .join('\n'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _scan,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: Text(l10n.scanQrCode),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

class _QrScanPage extends StatefulWidget {
  const _QrScanPage();

  @override
  State<_QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<_QrScanPage> {
  bool _handled = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.scanQrCode)),
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            onDetect: (capture) {
              if (_handled || capture.barcodes.isEmpty) return;
              final raw = capture.barcodes.first.rawValue;
              if (raw == null) return;
              final payload = parsePairingPayload(raw);
              if (payload == null) return;
              _handled = true;
              Navigator.of(context).pop(payload);
            },
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white, width: 2),
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                l10n.qrScanning,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
