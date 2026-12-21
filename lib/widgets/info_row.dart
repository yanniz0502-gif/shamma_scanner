import 'package:flutter/material.dart';

/// Ligne info partagée (icône + label + valeur).
/// Paramètres optionnels pour adapter le style à chaque écran.
Widget infoRow(
  IconData icon,
  String label,
  String value,
  Color valueColor, {
  double labelWidth = 90,
  double fontSize = 11,
  double verticalPadding = 2,
}) {
  return Padding(
    padding: EdgeInsets.symmetric(vertical: verticalPadding),
    child: Row(children: [
      Icon(icon, size: fontSize + 2, color: Colors.grey.shade600),
      const SizedBox(width: 6),
      SizedBox(
        width: labelWidth,
        child: Text(label, style: TextStyle(fontSize: fontSize, color: Colors.grey.shade500)),
      ),
      Expanded(
        child: Text(
          value,
          style: TextStyle(fontSize: fontSize, color: valueColor, fontFamily: 'monospace'),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ]),
  );
}
