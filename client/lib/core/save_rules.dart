import '../contract/contract.g.dart';

/// Windows 자동 저장 규칙. 실제 폴더 경로는 이 PC에만 저장한다(서버에는 바로가기 ID와 표시명만 있다).
class TypeRule {
  const TypeRule({required this.id, required this.kind, required this.folder, required this.realPath, this.enabled = true});
  final String id;
  final ItemKind kind;
  final String folder;
  final String realPath;
  final bool enabled;
}

class ApprovedFolder {
  const ApprovedFolder(this.folder, this.realPath);
  final String folder;

  /// 승인 시점의 실제 경로(링크로 바꿔치기된 폴더를 걸러 내는 기준)
  final String realPath;
}

enum SaveDecisionKind { folder, manual, error }

class SaveDecision {
  const SaveDecision.folder(ApprovedFolder this.target, this.source)
      : kind = SaveDecisionKind.folder,
        errorCode = null,
        message = null;
  const SaveDecision.manual()
      : kind = SaveDecisionKind.manual,
        target = null,
        source = null,
        errorCode = null,
        message = null;
  const SaveDecision.error(this.errorCode, this.message)
      : kind = SaveDecisionKind.error,
        target = null,
        source = null;

  final SaveDecisionKind kind;
  final ApprovedFolder? target;

  /// 어떤 규칙으로 정해졌는지: 'shortcut' | 'type' | 'default'
  final String? source;
  final String? errorCode;
  final String? message;
}

/// 우선순위: 직접 선택한 바로가기 → 유형별 규칙(화면에 보이는 순서의 첫 활성 규칙) → 기본 폴더.
/// 지정한 바로가기의 폴더가 없으면 다른 폴더로 조용히 저장하지 않고 실패를 돌려준다.
SaveDecision decideSaveFolder({
  required bool autoSave,
  required ItemKind kind,
  required String? shortcutId,
  required Map<String, ApprovedFolder> shortcutFolders,
  required List<TypeRule> typeRules,
  required ApprovedFolder? defaultFolder,
}) {
  if (!autoSave) return const SaveDecision.manual();
  if (shortcutId != null) {
    final target = shortcutFolders[shortcutId];
    if (target == null) {
      return const SaveDecision.error(
        'FOLDER_ACCESS_DENIED',
        '이 전송이 지정한 바로가기의 폴더가 이 PC에 없습니다. 바로가기 폴더를 다시 지정하거나 직접 저장해 주세요.',
      );
    }
    return SaveDecision.folder(target, 'shortcut');
  }
  for (final rule in typeRules) {
    if (rule.enabled && rule.kind == kind) return SaveDecision.folder(ApprovedFolder(rule.folder, rule.realPath), 'type');
  }
  if (defaultFolder == null) {
    return const SaveDecision.error('FOLDER_ACCESS_DENIED', '기본 수신 폴더가 아직 없습니다. 설정에서 폴더를 선택해 주세요.');
  }
  return SaveDecision.folder(defaultFolder, 'default');
}
