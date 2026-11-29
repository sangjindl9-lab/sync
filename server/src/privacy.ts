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
<p class="muted">시행일: 2026년 11월 29일 · 운영자: 이음소프트웨어</p>

<p>바로이음(이하 “앱”)은 사용자가 자신의 휴대폰·태블릿·PC 사이에서 사진, 파일, 링크, 텍스트를 주고받도록 돕는 서비스입니다.
앱은 회원가입(아이디·비밀번호)을 받지 않으며, 전송에 꼭 필요한 정보만 처리합니다.</p>

<h2>1. 처리하는 정보와 목적</h2>
<table>
  <tr><th>항목</th><th>목적</th><th>보관 기간</th></tr>
  <tr><td>기기 식별 정보(앱이 만든 기기 공개키, 기기 이름, 기기 종류·운영체제, 앱 설치 식별값)</td><td>내 기기 그룹 연결, 기기 인증, 전송 대상 표시</td><td>기기 연결 해제 또는 그룹 삭제 시까지</td></tr>
  <tr><td>사용자가 보낸 사진·동영상·파일·PDF, 텍스트, 링크</td><td>다른 내 기기로 전달(서버 중계)</td><td>받을 수 있게 된 때부터 기본 7일, 완료되지 않은 업로드는 24시간 뒤 자동 삭제</td></tr>
  <tr><td>전송 기록(파일 이름, 크기, 해시값, 보낸·받은 기기, 시각, 수신 상태)</td><td>전송 상태 표시, 중복 저장 방지</td><td>중계 보관 기간 종료 후 정리(내용 없이 상태만 일정 기간 유지 가능)</td></tr>
  <tr><td>접속 IP 주소, 요청 시각</td><td>연결 코드 무작위 대입 방지(요청 제한), 보안·장애 대응 로그</td><td>최대 30일</td></tr>
  <tr><td>푸시 알림 토큰(사용하는 경우)</td><td>새 전송 알림(전송 ID만 포함)</td><td>기기 연결 해제 시까지</td></tr>
</table>
<p>앱은 광고 식별자, 위치 정보, 연락처, 결제 정보를 수집하지 않으며, 광고나 사용자 분석 도구를 쓰지 않습니다.
카메라는 기기 연결용 QR 코드를 읽을 때만, 사진 보관함은 사용자가 보낼 항목을 고를 때만 사용합니다. 클립보드는 사용자가 켠 Windows ‘받으면 자동 복사’ 기능에서 새로 받은 텍스트를 붙여 넣을 때만 쓰며, 앱이 클립보드 내용을 읽거나 수집하지 않습니다.</p>

<h2>2. 제3자 제공 및 처리 위탁</h2>
<p>사용자의 정보를 제3자에게 판매하거나 제공하지 않습니다. 서비스 운영을 위해 다음 업체의 클라우드 인프라를 사용합니다.</p>
<ul>
  <li>Railway Corporation — 서버 및 데이터베이스 호스팅</li>
  <li>Tigris Data(Railway 객체 저장소) — 전송 중인 파일의 임시 보관(비공개 저장소)</li>
  <li>Google Firebase Cloud Messaging — 푸시 알림 전달(사용하는 경우, 전송 ID만 전달)</li>
</ul>
<p>데이터는 위 업체의 해외(미국·싱가포르 등) 데이터센터에 저장될 수 있습니다.</p>

<h2>3. 보호 조치</h2>
<ul>
  <li>기기와 서버 사이의 통신은 HTTPS로 암호화됩니다.</li>
  <li>파일은 비공개 저장소에 보관되며, 받는 기기에만 60초 이내 유효한 다운로드 주소가 발급됩니다.</li>
  <li>서버 로그에는 토큰, 파일 내용, 텍스트 내용을 기록하지 않습니다.</li>
  <li>바로이음은 서버를 거쳐 전달하는 방식이며 종단간 암호화를 제공하지 않습니다.</li>
</ul>

<h2>4. 사용자의 권리와 삭제 방법</h2>
<ul>
  <li><b>중계본 삭제:</b> 앱의 전송 상세 화면에서 ‘서버 중계본 삭제’를 누르면 서버의 파일·텍스트·링크가 즉시 삭제됩니다. 이미 기기에 저장한 사본은 그대로 남습니다.</li>
  <li><b>기기 연결 해제:</b> ‘내 기기’에서 기기를 해제하면 그 기기의 인증 정보가 폐기되고 더 이상 접근할 수 없습니다.</li>
  <li><b>전체 삭제 요청:</b> 아래 이메일로 요청하시면 기기 그룹과 관련 정보를 지체 없이 삭제합니다.</li>
</ul>

<h2>5. 아동의 개인정보</h2>
<p>앱은 만 14세 미만 아동을 대상으로 하지 않으며, 아동의 정보를 알면서 수집하지 않습니다.</p>

<h2>6. 문의처</h2>
<p>개인정보 보호 담당: 이음소프트웨어<br>이메일: <a href="mailto:pm999@naver.com">pm999@naver.com</a></p>

<h2>7. 변경</h2>
<p>이 방침이 바뀌면 이 페이지에 시행일과 함께 게시합니다.</p>
</body>
</html>`;
