import 'dart:math';

class MacGenerator {
  // La liste exacte de ton script Python
  static const List<String> prefixes = [
    '00:1A:79:', '78:A3:52:', '10:27:BE:', '6C:0D:C4:', 'A0:BB:3E:', 
    'D0:9F:D9:', '04:D6:AA:', '11:33:01:', '00:1C:19:', '1A:00:6A:', 
    '1A:00:FB:', '00:A1:79:', '00:1B:79:', '00:2A:79:'
  ];

  static List<String> generate(String prefix, int count, {bool sequential = false}) {
    final macs = <String>[];
    final random = Random();
    
    // Si mode séquentiel, on commence à 00:00:00
    int startNum = 0;

    for (int i = 0; i < count; i++) {
      int b1, b2, b3;
      
      if (sequential) {
        int current = startNum + i;
        b1 = (current >> 16) & 0xFF;
        b2 = (current >> 8) & 0xFF;
        b3 = current & 0xFF;
      } else {
        b1 = random.nextInt(256);
        b2 = random.nextInt(256);
        b3 = random.nextInt(256);
      }

      // Formatage en hexadécimal (ex: A0:BB:3E:XX:XX:XX)
      String hex1 = b1.toRadixString(16).padLeft(2, '0').toUpperCase();
      String hex2 = b2.toRadixString(16).padLeft(2, '0').toUpperCase();
      String hex3 = b3.toRadixString(16).padLeft(2, '0').toUpperCase();

      macs.add('$prefix$hex1:$hex2:$hex3');
    }
    return macs;
  }
}