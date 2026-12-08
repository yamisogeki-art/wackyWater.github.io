// QR remittance codes (see supabase/10_qr_remittance.sql).
// The server makes a 10-character code (0-9, A-F). The QR holds
// "WACKY-REMIT:<code>"; on screen it is shown as "ABCDE-12345".

const String kRemitQrPrefix = 'WACKY-REMIT:';

String remitQrData(String code) => '$kRemitQrPrefix$code';

/// "ABCDE12345" -> "ABCDE-12345"
String prettyRemitCode(String code) =>
    code.length == 10 ? '${code.substring(0, 5)}-${code.substring(5)}' : code;

/// Reads a scanned QR or a typed code. Returns the 10-character code, or null
/// if it is not a WackySmart remittance code.
String? parseRemitCode(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.toUpperCase().startsWith(kRemitQrPrefix)) s = s.substring(kRemitQrPrefix.length);
  s = s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  return RegExp(r'^[0-9A-F]{10}$').hasMatch(s) ? s : null;
}
