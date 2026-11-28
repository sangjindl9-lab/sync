/// PDF 주석·서명 좌표 계산(순수 함수 — 화면·라이브러리와 무관하게 테스트한다).
///
/// 화면에서 그린 좌표는 "보이는 페이지" 기준 정규화 값(0~1, 왼쪽 위 원점)으로 저장한다.
/// 확대·이동은 보기 전용이라 정규화 좌표에 영향을 주지 않는다.
/// 저장할 때는 페이지 회전(0/90/180/270)과 자르기 영역(CropBox)을 반영해
/// 회전하지 않은 페이지 좌표(포인트, 왼쪽 위 원점)로 바꾼다.
class PagePoint {
  const PagePoint(this.x, this.y);
  final double x;
  final double y;

  @override
  bool operator ==(Object other) => other is PagePoint && (other.x - x).abs() < 1e-6 && (other.y - y).abs() < 1e-6;
  @override
  int get hashCode => Object.hash(x.toStringAsFixed(4), y.toStringAsFixed(4));
  @override
  String toString() => 'PagePoint(${x.toStringAsFixed(2)}, ${y.toStringAsFixed(2)})';
}

class NormPoint {
  const NormPoint(this.u, this.v);
  final double u;
  final double v;
}

/// 회전하지 않은 페이지의 보이는 영역(자르기 반영). 단위는 포인트, 왼쪽 위 원점.
class PageBox {
  const PageBox({required this.width, required this.height, this.offsetX = 0, this.offsetY = 0, this.rotation = 0});

  /// 자르기 영역의 크기(회전 전)
  final double width;
  final double height;

  /// 자르기 영역이 페이지 원점에서 떨어진 거리(회전 전)
  final double offsetX;
  final double offsetY;

  /// 시계 방향 회전 각도: 0, 90, 180, 270
  final int rotation;

  int get _r => ((rotation % 360) + 360) % 360;

  /// 화면에 보이는 페이지의 크기(회전 반영)
  double get displayWidth => (_r == 90 || _r == 270) ? height : width;
  double get displayHeight => (_r == 90 || _r == 270) ? width : height;

  /// 보이는 페이지 기준 정규화 좌표 → 회전 전 페이지 좌표
  PagePoint toPage(double u, double v) {
    final double x;
    final double y;
    switch (_r) {
      case 90:
        x = v * width;
        y = (1 - u) * height;
        break;
      case 180:
        x = (1 - u) * width;
        y = (1 - v) * height;
        break;
      case 270:
        x = (1 - v) * width;
        y = u * height;
        break;
      default:
        x = u * width;
        y = v * height;
    }
    return PagePoint(x + offsetX, y + offsetY);
  }

  /// 회전 전 페이지 좌표 → 보이는 페이지 기준 정규화 좌표([toPage] 의 역)
  NormPoint toDisplay(double x, double y) {
    final px = (x - offsetX) / width;
    final py = (y - offsetY) / height;
    switch (_r) {
      case 90:
        return NormPoint(1 - py, px);
      case 180:
        return NormPoint(1 - px, 1 - py);
      case 270:
        return NormPoint(py, 1 - px);
      default:
        return NormPoint(px, py);
    }
  }

  /// 선 굵기: 보이는 페이지 너비에 대한 비율 → 포인트
  double strokeWidth(double normalized) => normalized * displayWidth;
}

/// 손그림 한 획. 좌표는 보이는 페이지 기준 정규화 값.
class InkStroke {
  InkStroke({required this.points, this.width = 0.004, this.color = 0xFF1A237E});
  final List<NormPoint> points;

  /// 보이는 페이지 너비에 대한 비율
  final double width;
  final int color;
}

/// 페이지 위에 놓은 서명. 획은 서명 상자 안의 정규화 좌표, 상자는 보이는 페이지 기준 정규화 좌표.
class PlacedSignature {
  PlacedSignature({required this.strokes, required this.left, required this.top, required this.width, required this.height, this.color = 0xFF000000});
  final List<List<NormPoint>> strokes;
  double left;
  double top;
  double width;
  double height;
  final int color;

  /// 서명 획을 페이지 기준 정규화 좌표의 획으로 펼친다.
  List<InkStroke> toInk({double strokeWidth = 0.0035}) => [
        for (final s in strokes)
          InkStroke(points: [for (final pt in s) NormPoint(left + pt.u * width, top + pt.v * height)], width: strokeWidth, color: color),
      ];

  /// 페이지 밖으로 나가지 않게 위치·크기를 맞춘다.
  void clampToPage() {
    width = width.clamp(0.05, 1.0).toDouble();
    height = height.clamp(0.02, 1.0).toDouble();
    left = left.clamp(0.0, 1.0 - width).toDouble();
    top = top.clamp(0.0, 1.0 - height).toDouble();
  }
}

/// 문서 전체의 편집분: 페이지 번호(0부터) → 획·서명
class PdfEdits {
  final Map<int, List<InkStroke>> ink = {};
  final Map<int, List<PlacedSignature>> signatures = {};

  bool get isEmpty => ink.values.every((l) => l.isEmpty) && signatures.values.every((l) => l.isEmpty);

  /// 저장할 때 쓰는, 페이지별 모든 획(주석 + 서명)
  List<InkStroke> strokesFor(int page) => [
        ...?ink[page],
        for (final s in signatures[page] ?? const <PlacedSignature>[]) ...s.toInk(),
      ];

  Iterable<int> get editedPages => {...ink.keys.where((k) => ink[k]!.isNotEmpty), ...signatures.keys.where((k) => signatures[k]!.isNotEmpty)};
}
