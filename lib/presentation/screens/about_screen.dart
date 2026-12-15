import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Sobre o app: compromisso de gratuidade e código aberto, créditos e avisos.
class AboutScreen extends StatefulWidget {
  const AboutScreen({super.key});

  /// Repositório público com o código-fonte.
  static const sourceUrl = 'https://github.com/khoriati/kRemote';

  /// Perfil do autor.
  static const authorUrl = 'https://github.com/khoriati';

  /// LinkedIn do autor.
  static const linkedinUrl = 'https://www.linkedin.com/in/khoriati';

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  String? _version;

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _version = '${info.version} (${info.buildNumber})');
    } catch (_) {
      // Sem informação de pacote (ex.: testes): a versão apenas não aparece.
    }
  }

  /// Abre o link no navegador; se não houver como, copia o endereço.
  Future<void> _open(String url) async {
    var opened = false;
    try {
      opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (opened || !mounted) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Link copiado: $url')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: cs.primary)),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Sobre e créditos')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SizedBox(height: 8),
          Icon(Icons.settings_remote, size: 56, color: cs.primary),
          const SizedBox(height: 12),
          Text('kRemote', textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
          if (_version != null)
            Text(
              'Versão $_version',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          const SizedBox(height: 16),
          Card(
            color: cs.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Gratuito e de código aberto. Sempre.',
                    style: theme.textTheme.titleMedium?.copyWith(color: cs.onPrimaryContainer),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'O kRemote é e sempre será gratuito e de código aberto. Não tem anúncios, compras, '
                    'assinatura nem versão paga, e não coleta nenhum dado seu.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: cs.onPrimaryContainer),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const Icon(Icons.code),
              title: const Text('Código-fonte no GitHub'),
              subtitle: const Text('github.com/khoriati/kRemote'),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => _open(AboutScreen.sourceUrl),
            ),
          ),
          section('Créditos'),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.person_outline),
                  title: const Text('Marcos Khoriati (KHORI)'),
                  subtitle: const Text('Criação e desenvolvimento · github.com/khoriati'),
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => _open(AboutScreen.authorUrl),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.work_outline),
                  title: const Text('LinkedIn'),
                  subtitle: const Text('linkedin.com/in/khoriati'),
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => _open(AboutScreen.linkedinUrl),
                ),
                const Divider(height: 1),
                const ListTile(
                  leading: Icon(Icons.business_outlined),
                  title: Text('MK Soft Serviços de Informática Ltda.'),
                  subtitle: Text('Publicação'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.article_outlined),
                  title: const Text('Licenças de código aberto'),
                  subtitle: const Text('Flutter e bibliotecas usadas pelo app'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      showLicensePage(context: context, applicationName: 'kRemote', applicationVersion: _version),
                ),
              ],
            ),
          ),
          section('Avisos'),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'O kRemote é um projeto independente, sem vínculo, patrocínio ou endosso de Google, Samsung, LG, '
                'Roku, Sony, Philips, Vizio ou de qualquer outro fabricante. Os nomes e marcas citados pertencem '
                'aos respectivos titulares e aparecem apenas para indicar compatibilidade.\n\n'
                'O app é oferecido como está, sem garantias. Funciona apenas na sua rede local, e as credenciais '
                'de emparelhamento ficam somente neste aparelho, em armazenamento seguro.',
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}
