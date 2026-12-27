import 'package:flutter/material.dart';
import '../domain/group_abbreviation.dart';
import 'theme.dart';

/// Presentation only: IDs, grouping, money and navigation stay with the reader.
class CompactRecordContent extends StatelessWidget {
  const CompactRecordContent({
    required this.date,
    required this.members,
    required this.quantitySize,
    required this.attributesReceipt,
    required this.cost,
    required this.onTap,
    this.showDate = true,
    this.memberGroups,
    this.memberGroupShortNames,
    super.key,
  });
  final String date, quantitySize, attributesReceipt, cost;
  final List<({String name, Color color})> members;
  final List<String?>? memberGroups;
  final List<String?>? memberGroupShortNames;
  final VoidCallback onTap;
  final bool showDate;

  String? _shortNameOf(int index) {
    final v =
        memberGroupShortNames != null && index < memberGroupShortNames!.length
        ? memberGroupShortNames![index]?.trim()
        : null;
    return (v == null || v.isEmpty) ? null : v;
  }

  String _groupOf(int index) {
    final explicit = memberGroups != null && index < memberGroups!.length
        ? memberGroups![index]?.trim()
        : null;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final label = members[index].name.trim();
    final dash = label.lastIndexOf('-');
    if (dash > 0) return label.substring(0, dash).trim();
    return '';
  }

  String _identityTitle() {
    if (members.isEmpty) return '成员未填写';
    if (members.length == 1) return members.first.name;
    final groups = <String>[];
    final shortByGroup = <String, String?>{};
    var hasUnknown = false;
    for (var i = 0; i < members.length; i++) {
      final g = _groupOf(i);
      if (g.isEmpty) {
        hasUnknown = true;
      } else if (!groups.contains(g)) {
        groups.add(g);
        shortByGroup[g] = _shortNameOf(i);
      }
    }
    if (groups.isEmpty) return members.first.name;
    if (groups.length == 1 && !hasUnknown) return groups.first;
    final parts = [
      for (final g in groups)
        resolveGroupAbbreviation(g, override: shortByGroup[g]),
      if (hasUnknown) '未填团',
    ];
    return parts.join(' · ');
  }

  Widget _colorDots() {
    final dots = <Widget>[
      for (var i = 0; i < members.length; i++)
        Container(
          key: ValueKey('record-color-dot-$i'),
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: members[i].color,
            shape: BoxShape.circle,
            border: Border.all(color: ChekiColors.inputBorder),
          ),
        ),
    ];
    if (dots.length <= 3) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < dots.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 4),
              child: dots[i],
            ),
        ],
      );
    }
    final columns = <List<Widget>>[];
    for (var i = 0; i < dots.length; i += 3) {
      columns.add(dots.sublist(i, i + 3 > dots.length ? dots.length : i + 3));
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var c = 0; c < columns.length; c++)
          Padding(
            padding: EdgeInsets.only(left: c == 0 ? 0 : 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var r = 0; r < columns[c].length; r++)
                  Padding(
                    padding: EdgeInsets.only(top: r == 0 ? 0 : 4),
                    child: columns[c][r],
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final names = members.map((m) => m.name).join('、');
    final summary = _identityTitle();
    return Semantics(
      button: true,
      label: [
        date,
        members.isEmpty ? '成员未填写' : names,
        quantitySize,
        attributesReceipt,
        if (cost.isNotEmpty) cost,
      ].join('，'),
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: onTap,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  constraints.maxWidth < 244 ||
                  MediaQuery.textScalerOf(context).scale(14) > 19;
              final identity = Column(
                key: const ValueKey('record-identity'),
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showDate) ...[
                    Text(
                      date,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        color: ChekiColors.muted,
                      ),
                    ),
                    const SizedBox(height: 4),
                  ],
                  ConstrainedBox(
                    constraints: BoxConstraints(minHeight: showDate ? 44 : 38),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (members.isNotEmpty) ...[
                          _colorDots(),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            summary,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 20,
                              height: 1.15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
              final details = Column(
                key: const ValueKey('record-facts'),
                crossAxisAlignment: stacked
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1.5),
                    child: Text(
                      quantitySize,
                      textAlign: stacked ? TextAlign.start : TextAlign.end,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: ChekiColors.ink,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1.5),
                    child: Text(
                      attributesReceipt
                          .replaceAll('领取信息未填写', '领取未填')
                          .replaceAll('属性未填写', '属性未填'),
                      textAlign: stacked ? TextAlign.start : TextAlign.end,
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: ChekiColors.muted,
                      ),
                    ),
                  ),
                  if (cost.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: ChekiColors.pink,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          cost,
                          textAlign: stacked ? TextAlign.start : TextAlign.end,
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.3,
                            fontWeight: FontWeight.w600,
                            color: ChekiColors.pinkInk,
                          ),
                        ),
                      ),
                    ),
                ],
              );
              return ConstrainedBox(
                constraints: BoxConstraints(minHeight: showDate ? 68 : 56),
                child: stacked
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          identity,
                          const SizedBox(height: 8),
                          details,
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(child: identity),
                          const SizedBox(width: 8),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: (constraints.maxWidth - 8) * 0.42,
                            ),
                            child: details,
                          ),
                        ],
                      ),
              );
            },
          ),
        ),
      ),
    );
  }
}
