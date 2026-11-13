// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html;

class ServerSources {
  // ==========================================
  // 1. URLSCAN.IO (Recherche d'URLs)
  // ==========================================
  static Future<List<String>> getUrlsFromUrlscan() async {
    try {
      // On utilise une requête plus large pour avoir des résultats récents
      final query = 'filename:"usbdisk.js"';
      final url = Uri.parse('https://urlscan.io/api/v1/search/?q=${Uri.encodeComponent(query)}&size=100');
      
      final response = await http.get(url);
      if (response.statusCode == 200) {
        // Décodage du JSON renvoyé par urlscan
        final Map<String, dynamic> data = jsonDecode(response.body);
        final List results = data['results'] ?? [];
        
        final Set<String> urls = {};
        for (var result in results) {
          // On récupère l'URL principale de la tâche
          if (result['task'] != null && result['task']['url'] != null) {
            urls.add(result['task']['url']);
          }
          // On récupère aussi les URLs listées par urlscan
          if (result['lists'] != null && result['lists']['urls'] != null) {
            for (var u in result['lists']['urls']) {
              urls.add(u.toString());
            }
          }
        }
        return urls.toList();
      }
    } catch (e) {
      print('Erreur urlscan: $e');
    }
    return [];
  }

  // ==========================================
  // 2. RENTRY.CO (Extraction d'URLs depuis un paste)
  // ==========================================
  static Future<List<String>> extractUrlsFromRentry() async {
    // Lien rentry de ton script original
    final targetUrl = "https://rentry.co/4vm8e89v"; 
    
    try {
      final response = await http.get(Uri.parse(targetUrl), headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.124 Safari/537.36'
      });

      if (response.statusCode == 200) {
        final document = html.parse(response.body);
        
        // 1. Vérifier si la page est vide ou fermée par son auteur
        final pageTitle = document.querySelector('title')?.text ?? '';
        final bodyText = document.body?.text ?? '';
        
        if (bodyText.trim().length < 200) {
          print('Rentry vide ou fermé (Titre: $pageTitle)');
          return [];
        }

        final Set<String> urls = {};
        
        // 2. Extraire tous les liens <a href="...">
        final links = document.querySelectorAll('a[href]');
        for (var link in links) {
          final href = link.attributes['href'];
          if (href != null && href.startsWith('http')) {
            urls.add(href);
          }
        }
        
        // 3. Extraire aussi les URLs en texte brut (au cas où ce ne sont pas des liens cliquables)
        final textRegex = RegExp(r'https?://[^\s]+');
        final matches = textRegex.allMatches(bodyText);
        for (var match in matches) {
          // Nettoyer la ponctuation à la fin de l'URL si besoin
          String cleanUrl = match.group(0)!;
          if (cleanUrl.endsWith('.') || cleanUrl.endsWith(',')) {
            cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
          }
          urls.add(cleanUrl);
        }

        return urls.toList();
      }
    } catch (e) {
      print('Erreur rentry: $e');
    }
    return [];
  }
}