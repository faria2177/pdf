import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_lock.dart';

/// Number pad for entering a PIN. [onDone] returns true when the PIN was accepted;
/// otherwise the dots shake and clear.
class PinPad extends StatefulWidget {
  const PinPad({required this.title, required this.onDone, this.subtitle, this.extra, this.length = 4, super.key});
  final String title;
  final String? subtitle;
  final int length;
  final Future<bool> Function(String pin) onDone;
  final Widget? extra; // e.g. fingerprint button

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  String _pin = '';
  bool _wrong = false;

  // after 5 wrong PINs in a row, each further try waits (30 s, 60 s, … up to 5 min)
  static int _fails = 0;
  static DateTime? _until;
  Timer? _tick;

  int get _wait {
    final u = _until;
    if (u == null) return 0;
    final s = u.difference(DateTime.now()).inSeconds;
    return s > 0 ? s + 1 : 0;
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _startTick() {
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() {});
      if (_wait == 0) t.cancel();
    });
  }

  Future<void> _tap(String d) async {
    if (_wait > 0) return;
    if (_pin.length >= widget.length) return;
    setState(() {
      _pin += d;
      _wrong = false;
    });
    if (_pin.length == widget.length) {
      final ok = await widget.onDone(_pin);
      if (!mounted) return;
      if (!ok) {
        HapticFeedback.heavyImpact();
        _fails++;
        if (_fails >= 5) {
          _until = DateTime.now().add(Duration(seconds: (30 * (1 << (_fails - 5).clamp(0, 3))).clamp(30, 300)));
          _startTick();
        }
        setState(() {
          _wrong = true;
          _pin = '';
        });
      } else {
        _fails = 0;
        _until = null;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget key(String label, {VoidCallback? onTap, Widget? child}) => Padding(
          padding: const EdgeInsets.all(8),
          child: SizedBox(
            width: 72,
            height: 72,
            child: child == null && label.isEmpty
                ? null
                : Material(
                    color: scheme.surfaceContainerHighest,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: onTap ?? () => _tap(label),
                      child: Center(child: child ?? Text(label, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w500))),
                    ),
                  ),
          ),
        );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.lock_outline, size: 40, color: scheme.primary),
        const SizedBox(height: 12),
        Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
        if (widget.subtitle != null) ...[
          const SizedBox(height: 4),
          Text(widget.subtitle!, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
        ],
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.length; i++)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 8),
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < _pin.length ? (_wrong ? scheme.error : scheme.primary) : null,
                  border: Border.all(color: _wrong ? scheme.error : scheme.outline, width: 2),
                ),
              ),
          ],
        ),
        SizedBox(
          height: 28,
          child: _wait > 0
              ? Center(child: Text('Too many tries. Wait $_wait s', style: TextStyle(color: scheme.error)))
              : _wrong
                  ? Center(child: Text('Wrong PIN', style: TextStyle(color: scheme.error)))
                  : null,
        ),
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ])
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [for (final d in row) key(d)]),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            widget.extra == null ? key('') : Padding(padding: const EdgeInsets.all(8), child: SizedBox(width: 72, height: 72, child: widget.extra)),
            key('0'),
            key('⌫',
                onTap: () => setState(() => _pin = _pin.isEmpty ? '' : _pin.substring(0, _pin.length - 1)),
                child: const Icon(Icons.backspace_outlined)),
          ],
        ),
      ],
    );
  }
}

/// Full-screen lock shown over the app while [AppLock.locked].
class LockScreen extends StatefulWidget {
  const LockScreen({super.key});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final lock = AppLock.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bio());
  }

  Future<void> _bio() async {
    if (await lock.authenticate()) lock.unlock();
  }

  @override
  Widget build(BuildContext context) {
    final bio = lock.biometric && lock.biometricAvailable;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: PinPad(
              title: 'Enter PIN',
              subtitle: 'CamStudio is locked',
              onDone: (pin) async {
                if (!lock.check(pin)) return false;
                lock.unlock();
                return true;
              },
              extra: bio
                  ? IconButton.filledTonal(iconSize: 30, onPressed: _bio, icon: const Icon(Icons.fingerprint))
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for a new PIN twice. Returns it, or null when cancelled.
Future<String?> askNewPin(BuildContext context) {
  return Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const _NewPinPage()));
}

class _NewPinPage extends StatefulWidget {
  const _NewPinPage();
  @override
  State<_NewPinPage> createState() => _NewPinPageState();
}

class _NewPinPageState extends State<_NewPinPage> {
  String? _first;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Set PIN')),
      body: Center(
        child: SingleChildScrollView(
          child: PinPad(
            key: ValueKey(_first == null),
            title: _first == null ? 'Choose a 4-digit PIN' : 'Enter it again',
            subtitle: _first == null ? "There's no way to recover a forgotten PIN" : null,
            onDone: (pin) async {
              if (_first == null) {
                setState(() => _first = pin);
                return true;
              }
              if (pin != _first) {
                setState(() => _first = null);
                return false;
              }
              Navigator.pop(context, pin);
              return true;
            },
          ),
        ),
      ),
    );
  }
}
