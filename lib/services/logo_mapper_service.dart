/// Mapping local nom de chaîne → URL logo officiel haute qualité.
///
/// Base pour les chaînes FR/BE populaires. Utilisé quand un serveur ne
/// fournit pas de logo (ou un logo moche basse définition).
///
/// Les URLs pointent vers des logos CDN publics largement réutilisés
/// (Wikimedia, logos officiels diffuseurs). Fallback gracieux côté UI
/// si le logo ne charge pas.
class LogoMapperService {
  static final Map<String, String> _logos = {
    // ── France : TNT + chaînes majeures ──
    'tf1': 'https://upload.wikimedia.org/wikipedia/commons/thumb/a/a7/TF1_logo_2013.svg/200px-TF1_logo_2013.svg.png',
    'france 2': 'https://upload.wikimedia.org/wikipedia/commons/thumb/b/b0/France_2_2018.svg/200px-France_2_2018.svg.png',
    'france 3': 'https://upload.wikimedia.org/wikipedia/commons/thumb/c/c7/France_3_2018.svg/200px-France_3_2018.svg.png',
    'france 4': 'https://upload.wikimedia.org/wikipedia/commons/thumb/2/28/France_4_2018.svg/200px-France_4_2018.svg.png',
    'france 5': 'https://upload.wikimedia.org/wikipedia/commons/thumb/5/5f/France_5_2018.svg/200px-France_5_2018.svg.png',
    'france info': 'https://upload.wikimedia.org/wikipedia/commons/thumb/e/e3/Franceinfo.svg/200px-Franceinfo.svg.png',
    'franceinfo': 'https://upload.wikimedia.org/wikipedia/commons/thumb/e/e3/Franceinfo.svg/200px-Franceinfo.svg.png',
    'arte': 'https://upload.wikimedia.org/wikipedia/commons/thumb/3/37/Arte-Logo-2011.svg/200px-Arte-Logo-2011.svg.png',
    'm6': 'https://upload.wikimedia.org/wikipedia/commons/thumb/2/2a/M6_2020.svg/200px-M6_2020.svg.png',
    'w9': 'https://upload.wikimedia.org/wikipedia/commons/thumb/4/4b/W9_logo_2012.svg/200px-W9_logo_2012.svg.png',
    '6ter': 'https://upload.wikimedia.org/wikipedia/commons/thumb/8/82/6ter_logo_2015.svg/200px-6ter_logo_2015.svg.png',
    'c8': 'https://upload.wikimedia.org/wikipedia/commons/thumb/5/5a/C8_logo_2016.svg/200px-C8_logo_2016.svg.png',
    'cstar': 'https://upload.wikimedia.org/wikipedia/commons/thumb/a/a4/CStar_2016.svg/200px-CStar_2016.svg.png',
    'cnews': 'https://upload.wikimedia.org/wikipedia/commons/thumb/5/5f/CNews_logo_2018.svg/200px-CNews_logo_2018.svg.png',
    'bfm tv': 'https://upload.wikimedia.org/wikipedia/commons/thumb/6/6b/BFMTV.svg/200px-BFMTV.svg.png',
    'bfmtv': 'https://upload.wikimedia.org/wikipedia/commons/thumb/6/6b/BFMTV.svg/200px-BFMTV.svg.png',
    'tfx': 'https://upload.wikimedia.org/wikipedia/commons/thumb/3/3c/TFX_logo_2018.svg/200px-TFX_logo_2018.svg.png',
    'tmc': 'https://upload.wikimedia.org/wikipedia/commons/thumb/e/e4/TMC_logo_2016.svg/200px-TMC_logo_2016.svg.png',
    'lci': 'https://upload.wikimedia.org/wikipedia/commons/thumb/2/2d/LCI_logo_2016.svg/200px-LCI_logo_2016.svg.png',
    'gulli': 'https://upload.wikimedia.org/wikipedia/commons/thumb/0/07/Gulli_logo_2019.svg/200px-Gulli_logo_2019.svg.png',
    'rmc découverte': 'https://upload.wikimedia.org/wikipedia/commons/thumb/5/5e/RMC_D%C3%A9couverte_-_2017.svg/200px-RMC_D%C3%A9couverte_-_2017.svg.png',
    'rmc story': 'https://upload.wikimedia.org/wikipedia/commons/thumb/8/8c/RMC_Story_-_Logo_2017.svg/200px-RMC_Story_-_Logo_2017.svg.png',
    'cherie 25': 'https://upload.wikimedia.org/wikipedia/commons/thumb/a/a0/Ch%C3%A9rie_25_logo.svg/200px-Ch%C3%A9rie_25_logo.svg.png',
    // ── France : Canal+ et bouquets ──
    'canal+': 'https://upload.wikimedia.org/wikipedia/commons/thumb/0/01/Canal%2B.svg/200px-Canal%2B.svg.png',
    'canal plus': 'https://upload.wikimedia.org/wikipedia/commons/thumb/0/01/Canal%2B.svg/200px-Canal%2B.svg.png',
    'canal+ sport': 'https://upload.wikimedia.org/wikipedia/commons/thumb/4/4a/Canal%2B_Sport.svg/200px-Canal%2B_Sport.svg.png',
    'canal+ cinema': 'https://upload.wikimedia.org/wikipedia/commons/thumb/6/6a/Canal%2B_Cin%C3%A9ma.svg/200px-Canal%2B_Cin%C3%A9ma.svg.png',
    'ocs max': 'https://upload.wikimedia.org/wikipedia/commons/thumb/7/7e/OCS_Max_logo.svg/200px-OCS_Max_logo.svg.png',
    'ocs city': 'https://upload.wikimedia.org/wikipedia/commons/thumb/4/4c/OCS_City_logo.svg/200px-OCS_City_logo.svg.png',
    'ocs choc': 'https://upload.wikimedia.org/wikipedia/commons/thumb/f/fc/OCS_Choc_logo.svg/200px-OCS_Choc_logo.svg.png',
    'eurosport 1': 'https://upload.wikimedia.org/wikipedia/commons/thumb/4/40/Eurosport_1_Logo.svg/200px-Eurosport_1_Logo.svg.png',
    'eurosport 2': 'https://upload.wikimedia.org/wikipedia/commons/thumb/e/e1/Eurosport_2_Logo.svg/200px-Eurosport_2_Logo.svg.png',
    'bein sports 1': 'https://upload.wikimedia.org/wikipedia/commons/thumb/4/42/BeIN_Sports_1_logo.svg/200px-BeIN_Sports_1_logo.svg.png',
    'bein sports 2': 'https://upload.wikimedia.org/wikipedia/commons/thumb/b/b8/BeIN_Sports_2_logo.svg/200px-BeIN_Sports_2_logo.svg.png',
    'bein sports 3': 'https://upload.wikimedia.org/wikipedia/commons/thumb/c/cd/BeIN_Sports_3_logo.svg/200px-BeIN_Sports_3_logo.svg.png',
    'rmc sport 1': 'https://upload.wikimedia.org/wikipedia/commons/thumb/b/b3/RMC_Sport_1_logo_2018.svg/200px-RMC_Sport_1_logo_2018.svg.png',
    'national geographic': 'https://upload.wikimedia.org/wikipedia/commons/thumb/f/fc/Natgeologo.svg/200px-Natgeologo.svg.png',
    'discovery channel': 'https://upload.wikimedia.org/wikipedia/commons/thumb/2/27/Discovery_Channel_logo.svg/200px-Discovery_Channel_logo.svg.png',
    // ── Belgique ──
    'rtl tvi': 'https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/RTL_TVI_logo_2017.svg/200px-RTL_TVI_logo_2017.svg.png',
    'club rtl': 'https://upload.wikimedia.org/wikipedia/commons/thumb/f/f0/Club_RTL.svg/200px-Club_RTL.svg.png',
    'plug rtl': 'https://upload.wikimedia.org/wikipedia/commons/thumb/7/7c/Plug_RTL.svg/200px-Plug_RTL.svg.png',
    'la une': 'https://upload.wikimedia.org/wikipedia/commons/thumb/6/60/La_Une_logo_2017.svg/200px-La_Une_logo_2017.svg.png',
    'tipik': 'https://upload.wikimedia.org/wikipedia/commons/thumb/d/d9/Tipik_logo_2020.svg/200px-Tipik_logo_2020.svg.png',
    'la trois': 'https://upload.wikimedia.org/wikipedia/commons/thumb/d/dc/La_Trois_logo_2017.svg/200px-La_Trois_logo_2017.svg.png',
    'ab3': 'https://upload.wikimedia.org/wikipedia/commons/thumb/0/0b/AB3_logo_2021.svg/200px-AB3_logo_2021.svg.png',
  };

  /// Retourne l'URL du logo pour un nom de chaîne, ou null si aucun match.
  /// Matching case-insensitive + strip accents + ignore qualité (HD/FHD/4K).
  static String? lookup(String channelName) {
    final key = _normalize(channelName);
    if (key.isEmpty) return null;
    // Match exact
    if (_logos.containsKey(key)) return _logos[key];
    // Match par préfixe (ex: "TF1 HD" → "tf1")
    for (final e in _logos.entries) {
      if (key.startsWith(e.key)) return e.value;
    }
    return null;
  }

  /// Utilise le logo du serveur si présent, sinon tente le mapping.
  static String? resolve(String? serverLogo, String channelName) {
    if (serverLogo != null && serverLogo.isNotEmpty && serverLogo != 'null') return serverLogo;
    return lookup(channelName);
  }

  static String _normalize(String s) {
    var out = s.toLowerCase().trim();
    // Retirer qualité
    out = out.replaceAll(RegExp(r'\s*(hd|fhd|uhd|4k|sd|hevc)\s*$', caseSensitive: false), '');
    // Enlever accents courants
    const accents = {'é':'e','è':'e','ê':'e','ë':'e','à':'a','â':'a','ä':'a',
                     'î':'i','ï':'i','ô':'o','ö':'o','ù':'u','û':'u','ü':'u','ç':'c'};
    accents.forEach((k, v) => out = out.replaceAll(k, v));
    // Compacter espaces
    out = out.replaceAll(RegExp(r'\s+'), ' ').trim();
    return out;
  }

  /// Nombre de chaînes dans la base (pour UI stats).
  static int get count => _logos.length;
}
