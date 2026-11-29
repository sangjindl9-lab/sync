import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

class PrivacyNoticeScreen extends StatelessWidget {
  const PrivacyNoticeScreen({super.key});

  static const policyUrl = String.fromEnvironment('BAROIEUM_PRIVACY_URL');

  @override
  Widget build(BuildContext context) {
    final url = Uri.tryParse(policyUrl);
    final showPolicy = url != null && url.scheme == 'https' && url.host.isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('개인정보 안내')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('바로이음 · 이음소프트웨어', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          const Text('바로이음은 별도 회원 가입 없이 승인한 기기 간에 사진, 문서, 링크, 텍스트 등을 전송합니다. 전송에는 기기 이름·종류·설치 식별자, 기기 인증 및 전송 기록이 사용됩니다.'),
          const SizedBox(height: 12),
          const Text('전송은 서버를 거치며 HTTPS를 사용합니다. 종단간 암호화는 지원하지 않습니다. 운영자가 중계 중인 내용에 기술적으로 접근할 수 있습니다. 서버 중계본 삭제는 기기에 이미 저장된 사본을 지우지 않습니다.'),
          const SizedBox(height: 12),
          const Text('Android QR 스캔에는 Google ML Kit가 사용됩니다. 카메라 입력과 인식 결과의 처리는 기기에서 이루어지며, SDK의 진단·사용 관련 정보는 Google로 전송될 수 있습니다. 카메라 대신 수동 연결 코드를 사용할 수 있습니다.'),
          const SizedBox(height: 12),
          const SelectableText('개인정보 문의: pm999@naver.com'),
          if (showPolicy)
            TextButton(
              onPressed: () async {
                try {
                  if (await launchUrl(Uri.parse(policyUrl), mode: LaunchMode.externalApplication)) return;
                } catch (_) {
                  // Keep the URL visible if the platform cannot open a browser.
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('브라우저를 열 수 없습니다. 아래 주소를 복사해 주세요.')),
                  );
                }
              },
              child: const Text('전체 개인정보처리방침 열기'),
            ),
          if (showPolicy) SelectableText(policyUrl),
        ],
      ),
    );
  }
}
