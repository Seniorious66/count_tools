import '../domain/live_event_contract.dart';
import '../domain/venue_lookup.dart';
import 'bi_query.dart';
import 'record_cost.dart';
import 'spending_query.dart';

final class EventVenueStat {
  const EventVenueStat({
    required this.canonicalVenue,
    required this.totalCount,
    required this.attendedCount,
    required this.ticketSpend,
    required this.rawVariants,
  });

  final String canonicalVenue;
  final int totalCount;
  final int attendedCount;
  final double ticketSpend;
  final Set<String> rawVariants;
}

final class EventGroupStat {
  const EventGroupStat({
    required this.name,
    required this.seenCount,
    required this.starredCount,
  });

  final String name;
  final int seenCount;
  final int starredCount;
}

final class EventBiReport {
  const EventBiReport({
    required this.periodLabel,
    required this.interestedCount,
    required this.boughtCount,
    required this.attendedCount,
    required this.pricedEventCount,
    required this.totalTicketSpend,
    required this.chekiSpend,
    required this.topVenues,
    required this.topGroups,
  });

  final String periodLabel;
  final int interestedCount;
  final int boughtCount;
  final int attendedCount;
  final int pricedEventCount;
  final double totalTicketSpend;
  final double chekiSpend;
  final List<EventVenueStat> topVenues;
  final List<EventGroupStat> topGroups;

  double get totalOshiSpend => chekiSpend + totalTicketSpend;
  double? get avgTicketSpend =>
      pricedEventCount == 0 ? null : totalTicketSpend / pricedEventCount;
  double? get buyRate =>
      interestedCount == 0 ? null : boughtCount / interestedCount;
  double? get attendRate =>
      interestedCount == 0 ? null : attendedCount / interestedCount;
}

/// Computes non-gift Cheki spending (strictly excluding 赠送 / 赠券) for [period].
double computeChekiCashSpend(
  BiSnapshot source,
  BiPeriod period, {
  String? groupId,
}) {
  final report = SpendingReport(source, period);
  final total = RecordCost();
  for (final line in report.lines) {
    // DEC-103: Total Oshi Spending = Cheki + Live Event Tickets (never gifted coupons).
    if (line.kind == '赠送') continue;
    if (groupId != null && !line.relatedGroups.contains(groupId)) continue;
    total.combine(line.amount);
  }
  if (!total.hasAmount) return 0;
  return total.known.numerator.toDouble() / total.known.denominator.toDouble();
}

/// Computes Live Event BI & Total Oshi Spending for [period], unifying venue
/// names via city-aware [VenueLookup] so same-city aliases merge while
/// multi-city chains (e.g. 上海 MAO vs 广州 MAO) stay strictly separate.
EventBiReport computeEventBi({
  required List<LiveEvent> events,
  required BiPeriod period,
  required double chekiSpend,
  String? groupId,
  Map<String, String> groupNamesById = const {},
  List<VenueRule> customVenueRules = const [],
}) {
  final filtered = events.where((ev) {
    if (!period.contains(ev.occurredOn)) return false;
    if (groupId != null) {
      return ev.slots.any((s) => s.groupId == groupId);
    }
    return true;
  }).toList();

  var bought = 0;
  var attended = 0;
  var pricedCount = 0;
  var totalTicket = 0.0;

  final venueMap = VenueLookup.buildCanonicalMap(
    filtered.map((e) => e.venue),
    customRules: customVenueRules,
  );
  final venueAgg = <String, ({int total, int attended, double spend, Set<String> variants})>{};
  final groupAgg = <String, ({String label, int seen, int starred})>{};

  for (final ev in filtered) {
    if (ev.ticketPurchased) bought++;
    if (ev.attended) attended++;
    final price = ev.ticketPurchased ? ev.ticketPriceNumber : null;
    if (price != null) {
      totalTicket += price;
      pricedCount++;
    }

    final rawVenue = ev.venue?.trim();
    if (rawVenue != null && rawVenue.isNotEmpty) {
      final canon = venueMap[rawVenue] ?? VenueLookup.resolve(rawVenue, customRules: customVenueRules);
      final cur = venueAgg[canon] ?? (total: 0, attended: 0, spend: 0.0, variants: <String>{});
      cur.variants.add(rawVenue);
      venueAgg[canon] = (
        total: cur.total + 1,
        attended: cur.attended + (ev.attended ? 1 : 0),
        spend: cur.spend + (price ?? 0.0),
        variants: cur.variants,
      );
    }

    // Count performing groups seen at attended events (deduplicated per event).
    if (ev.attended) {
      final seenInEvent = <String, ({String label, bool starred})>{};
      for (final slot in ev.slots) {
        if (slot.isInterlude) continue;
        final key = slot.groupId ?? slot.rawName.trim().toLowerCase();
        final label = (slot.groupId != null ? groupNamesById[slot.groupId!] : null) ??
            slot.rawName.trim();
        final prev = seenInEvent[key];
        seenInEvent[key] = (
          label: prev?.label ?? label,
          starred: (prev?.starred ?? false) || slot.starred,
        );
      }
      for (final entry in seenInEvent.entries) {
        final cur = groupAgg[entry.key] ?? (label: entry.value.label, seen: 0, starred: 0);
        groupAgg[entry.key] = (
          label: cur.label,
          seen: cur.seen + 1,
          starred: cur.starred + (entry.value.starred ? 1 : 0),
        );
      }
    }
  }

  final venues = [
    for (final e in venueAgg.entries)
      EventVenueStat(
        canonicalVenue: e.key,
        totalCount: e.value.total,
        attendedCount: e.value.attended,
        ticketSpend: e.value.spend,
        rawVariants: e.value.variants,
      ),
  ]..sort((a, b) {
      final c1 = b.attendedCount.compareTo(a.attendedCount);
      if (c1 != 0) return c1;
      final c2 = b.totalCount.compareTo(a.totalCount);
      if (c2 != 0) return c2;
      return a.canonicalVenue.compareTo(b.canonicalVenue);
    });

  final groups = [
    for (final e in groupAgg.values)
      EventGroupStat(
        name: e.label,
        seenCount: e.seen,
        starredCount: e.starred,
      ),
  ]..sort((a, b) {
      final c1 = b.seenCount.compareTo(a.seenCount);
      if (c1 != 0) return c1;
      final c2 = b.starredCount.compareTo(a.starredCount);
      if (c2 != 0) return c2;
      return a.name.compareTo(b.name);
    });

  return EventBiReport(
    periodLabel: period.label,
    interestedCount: filtered.length,
    boughtCount: bought,
    attendedCount: attended,
    pricedEventCount: pricedCount,
    totalTicketSpend: totalTicket,
    chekiSpend: chekiSpend,
    topVenues: venues,
    topGroups: groups,
  );
}
