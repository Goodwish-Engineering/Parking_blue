class ApiEndpoints {
  static var baseUrl = "";

  /// True when this POS talks to a server inside the building -- a mall's own PC on the
  /// local network (e.g. http://192.168.1.220) -- rather than our cloud.
  static bool get isOnsitePc => isPrivateAddress(baseUrl);

  /// Whether [url] points at a local-network address (10.x, 172.16-31.x, 192.168.x).
  static bool isPrivateAddress(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    final parts = host.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((n) => n == null)) return false;
    final a = parts[0]!, b = parts[1]!;
    return a == 10 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31);
  }
}
