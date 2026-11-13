class ProxyManager {
  final List<String> _proxies = [];
  int _index = 0;
  bool enabled = false;

  void loadFromLines(List<String> lines) {
    _proxies.clear();
    for (var line in lines) {
      final clean = line.trim();
      if (clean.isNotEmpty && !clean.startsWith('#')) {
        _proxies.add(clean);
      }
    }
    enabled = _proxies.isNotEmpty;
  }

  // Retourne le proxy sous forme de Map pour dio
  Map<String, String>? getProxy() {
    if (!enabled || _proxies.isEmpty) return null;
    
    // Rotation simple
    final p = _proxies[_index % _proxies.length];
    _index++;
    
    return {'http': p, 'https': p};
  }

  int get total => _proxies.length;
}