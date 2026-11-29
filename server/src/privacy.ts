// 스토어 제출용 공개 개인정보처리방침 페이지 (/privacy). 인증 없이 열린다.
export const PRIVACY_HTML = `<!DOCTYPE html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>바로이음 개인정보처리방침</title>
<style>
  body { font-family: -apple-system, "Malgun Gothic", "Apple SD Gothic Neo", sans-serif; max-width: 760px; margin: 0 auto; padding: 32px 20px 64px; line-height: 1.7; color: #1d1d1f; }
  h1 { font-size: 1.6rem; margin-bottom: 4px; }
  h2 { font-size: 1.15rem; margin-top: 32px; border-bottom: 1px solid #e5e5e5; padding-bottom: 6px; }
  table { border-collapse: collapse; width: 100%; font-size: .95rem; }
  th, td { border: 1px solid #ddd; padding: 8px; vertical-align: top; text-align: left; }
  th { background: #f6f6f6; }
  .muted { color: #666; font-size: .9rem; }
</style>
</head>
<body>
<h1>바로이음 개인정보처리방침</h1>
<p class="muted">운영자: 이음소프트웨어 · 적용 대상: 바로이음</p>

<p>바로이음(이하 “앱”)은 사용자가 자신의 휴대폰·태블릿·PC 사이에서 사진, 파일, 링크, 텍스트를 주고받도록 돕는 서비스입니다.
앱은 회원가입(아이디·비밀번호)을 받지 않으며, 전송에 꼭 필요한 정보만 처리합니다.</p>

<h2>1. 처리하는 정보와 목적</h2>
<ul>
<li>기기 이름·종류·운영체제·설치 식별값과 앱에서 만든 공개 키는 기기 연결과 인증에 사용합니다. 개인 키는 기기에 보관합니다.</li>
<li>직접 선택한 사진·동영상·문서·파일·텍스트·링크와 파일 이름, 크기, 해시, 발신·수신 기기, 전송 상태와 시각을 전송 및 수신 확인에 사용합니다.</li>
<li>접속 IP는 연결 요청 제한 등 악용 방지에 사용됩니다. 요청 방식·경로와 요청 ID 및 오류 같은 운영 정보가 기록될 수 있습니다.</li>
</ul>
<h2>2. 전송 및 외부 서비스</h2>
<p>지정한 기기에서 전송 내용을 받을 수 있습니다. HTTPS로 전송하고 접근이 제한된 저장소에서 중계하지만 종단간 암호화를 제공하지 않습니다. 중계 중인 내용에 서버 운영자가 기술적으로 접근할 수 있습니다.</p>
<p>서버 중계와 파일 저장에는 Railway Corporation의 인프라를 사용합니다. 확인한 운영 API와 파일 중계 저장소의 리전은 싱가포르입니다. 기기를 등록하거나 연결·전송할 때 해당 정보가 인터넷을 통해 전송됩니다. 중계를 원치 않으면 기기 등록과 전송을 시작하지 않을 수 있으며, 이 경우 해당 기능을 이용할 수 없습니다. 인프라 정보 문의: <a href="mailto:privacy@railway.com">privacy@railway.com</a>.</p>
<p>Android QR 인식에는 Google ML Kit가 사용됩니다. 카메라 입력과 인식 결과 처리는 기기에서 이루어집니다. SDK는 앱·기기 정보, 설치 식별자와 성능·이용 지표 등을 진단·분석 목적으로 Google에 보낼 수 있습니다. 다른 기기의 입력 코드를 직접 입력해 연결할 수도 있습니다. <a href="https://developers.google.com/ml-kit/terms">Google ML Kit 개인정보 안내</a></p>
<h2>3. 보관과 삭제</h2>
<ul><li>전송 가능한 중계본은 기본 7일, 미완료 업로드는 기본 24시간 후 만료 대상으로 처리됩니다. 저장소 정리 작업은 만료 후 진행되며 실패한 정리는 다시 처리됩니다.</li>
<li>앱에서 중계본 삭제를 누르면 만료 처리를 요청합니다. 이미 기기에 저장한 사본은 각 기기에서 별도로 삭제해야 합니다.</li>
<li>연결 해제는 해당 기기의 접근을 차단합니다. 파일 본문의 만료 또는 기기 연결 해제가 기기·전송 기록이나 백업 전체의 즉시 삭제를 뜻하지는 않습니다.</li></ul>
<h2>4. 접근 권한과 문의</h2>
<p>카메라는 QR 인식을 선택한 경우, 파일이나 사진은 사용자가 선택하거나 공유한 경우에 접근합니다. 개인정보 열람·정정·삭제·처리정지와 관련한 문의는 이음소프트웨어 <a href="mailto:pm999@naver.com">pm999@naver.com</a>으로 보내주세요. 확인 코드, 비밀번호, 전송한 파일 원본은 보내지 마세요.</p>
</body>
</html>`;
