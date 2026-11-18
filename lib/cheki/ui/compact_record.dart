import 'package:flutter/material.dart';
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
    super.key,
  });
  final String date, quantitySize, attributesReceipt, cost;
  final List<({String name, Color color})> members;
  final VoidCallback onTap;
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final names = members.map((m) => m.name).join('、');
    final summary = members.isEmpty ? '成员未填写' : members.first.name;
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
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final m in members.take(3))
                                Container(
                                  width: 8,
                                  height: 8,
                                  margin: const EdgeInsets.symmetric(
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: m.color,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: ChekiColors.inputBorder,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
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
                        if (members.length > 1) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: ChekiColors.blue,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '等${members.length}人',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: ChekiColors.blueInk,
                              ),
                            ),
                          ),
                        ],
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
                          Expanded(flex: 5, child: identity),
                          const SizedBox(width: 8),
                          Expanded(flex: 5, child: details),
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
