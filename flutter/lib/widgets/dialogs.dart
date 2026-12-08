import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

Future<String?> askPassword(BuildContext context, String fileName, {bool retry = false}) {
  final controller = TextEditingController();
  return showDialog<String?>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text(retry ? 'Wrong password' : 'Password required'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('"$fileName" is protected.', maxLines: 2, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.visiblePassword,
            decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
            onSubmitted: (v) => closeDialog(context, v),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => closeDialog(context, null), child: const Text('Cancel')),
        FilledButton(onPressed: () => closeDialog(context, controller.text), child: const Text('Open')),
      ],
    ),
  );
}

Future<String?> askText(
  BuildContext context, {
  required String title,
  String? hint,
  String? initial,
  String? helper,
  TextInputType keyboardType = TextInputType.text,
  String okLabel = 'OK',
}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String?>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        keyboardType: keyboardType,
        decoration: InputDecoration(hintText: hint, helperText: helper, helperMaxLines: 3, border: const OutlineInputBorder()),
        onSubmitted: (v) => closeDialog(context, v),
      ),
      actions: [
        TextButton(onPressed: () => closeDialog(context, null), child: const Text('Cancel')),
        FilledButton(onPressed: () => closeDialog(context, controller.text), child: Text(okLabel)),
      ],
    ),
  );
}

Future<bool> confirm(BuildContext context, String message, {String ok = 'OK', String title = 'Are you sure?'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => closeDialog(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => closeDialog(context, true), child: Text(ok)),
      ],
    ),
  );
  return r ?? false;
}

void toast(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), behavior: SnackBarBehavior.floating));
}

/// Runs [task] behind a modal progress indicator.
Future<T?> withProgress<T>(BuildContext context, String label, Future<T> Function() task) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 20),
            Expanded(child: Text(label)),
          ],
        ),
      ),
    ),
  );
  nav.push(route);
  try {
    return await task();
  } catch (e) {
    if (context.mounted) toast(context, 'Error: $e');
    return null;
  } finally {
    removeRouteSafely(nav, route);
  }
}

/// Closes the dialog [context] belongs to — that dialog only. A plain
/// Navigator.pop closes whatever is on top, which after a double tap or a
/// screen opened over the dialog was the wrong page (crash: "bool is not a
/// subtype of List<String>?", then "No element").
void closeDialog<T>(BuildContext context, [T? result]) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final nav = Navigator.of(context);
  if (route.isCurrent) {
    nav.pop(result);
  } else {
    nav.removeRoute(route);
  }
}

/// Removes [route] wherever it is in [nav]'s stack, if it is still there.
void removeRouteSafely(NavigatorState nav, Route<dynamic> route) {
  if (!route.isActive) return;
  if (route.isCurrent) {
    nav.pop();
  } else {
    nav.removeRoute(route);
  }
}

Future<void> copyText(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) toast(context, 'Copied');
}

/// Asks for a 4–8 digit PIN (hidden digits).
Future<String?> askPin(BuildContext context, {required String title, String? message, String okLabel = 'OK'}) {
  final controller = TextEditingController();
  return showDialog<String?>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final ok = RegExp(r'^\d{4,8}$').hasMatch(controller.text);
        return AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (message != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(message)),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: true,
                maxLength: 8,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22, letterSpacing: 8),
                decoration: const InputDecoration(hintText: 'PIN', border: OutlineInputBorder(), counterText: ''),
                onChanged: (_) => setState(() {}),
                onSubmitted: (v) {
                  if (RegExp(r'^\d{4,8}$').hasMatch(v)) closeDialog(context, v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => closeDialog(context, null), child: const Text('Cancel')),
            FilledButton(onPressed: ok ? () => closeDialog(context, controller.text) : null, child: Text(okLabel)),
          ],
        );
      },
    ),
  );
}
