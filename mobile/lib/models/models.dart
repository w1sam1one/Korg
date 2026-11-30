import 'package:latlong2/latlong.dart';

enum BinStatus { ok, snartFull, full }

BinStatus binStatusFromApi(String? s) => switch (s) {
      'full' => BinStatus.full,
      'snart_full' => BinStatus.snartFull,
      _ => BinStatus.ok,
    };

String binStatusToApi(BinStatus s) => switch (s) {
      BinStatus.ok => 'ok',
      BinStatus.snartFull => 'snart_full',
      BinStatus.full => 'full',
    };

String binStatusLabel(BinStatus s) => switch (s) {
      BinStatus.ok => 'OK',
      BinStatus.snartFull => 'SNART FULL',
      BinStatus.full => 'FULL',
    };

DateTime? _date(Object? v) => v is String ? DateTime.parse(v) : null;

/// Korg
class Bin {
  final int id;
  final String name;
  final double lat;
  final double lng;
  final int? areaId;
  final String? areaName;
  final BinStatus status;
  final DateTime? statusUpdatedAt;
  final DateTime? lastEmptiedAt;
  final int? lastEmptiedBy;
  final String? lastEmptiedByName;

  /// Löst fält för en framtida RFID-koppling. Visas bara som text i denna fas.
  final String lockMethod;

  const Bin({
    required this.id,
    required this.name,
    required this.lat,
    required this.lng,
    this.areaId,
    this.areaName,
    this.status = BinStatus.ok,
    this.statusUpdatedAt,
    this.lastEmptiedAt,
    this.lastEmptiedBy,
    this.lastEmptiedByName,
    this.lockMethod = 'nyckel',
  });

  LatLng get point => LatLng(lat, lng);

  factory Bin.fromJson(Map<String, dynamic> j) => Bin(
        id: j['id'] as int,
        name: j['name'] as String,
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
        areaId: j['area_id'] as int?,
        areaName: j['area_name'] as String?,
        status: binStatusFromApi(j['status'] as String?),
        statusUpdatedAt: _date(j['status_updated_at']),
        lastEmptiedAt: _date(j['last_emptied_at']),
        lastEmptiedBy: j['last_emptied_by'] as int?,
        lastEmptiedByName: j['last_emptied_by_name'] as String?,
        lockMethod: (j['lock_method'] as String?) ?? 'nyckel',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'lat': lat,
        'lng': lng,
        'area_id': areaId,
        'area_name': areaName,
        'status': binStatusToApi(status),
        'status_updated_at': statusUpdatedAt?.toUtc().toIso8601String(),
        'last_emptied_at': lastEmptiedAt?.toUtc().toIso8601String(),
        'last_emptied_by': lastEmptiedBy,
        'last_emptied_by_name': lastEmptiedByName,
        'lock_method': lockMethod,
      };

  Bin withStatus(BinStatus s, DateTime? at) => Bin(
        id: id,
        name: name,
        lat: lat,
        lng: lng,
        areaId: areaId,
        areaName: areaName,
        status: s,
        statusUpdatedAt: at,
        lastEmptiedAt: lastEmptiedAt,
        lastEmptiedBy: lastEmptiedBy,
        lastEmptiedByName: lastEmptiedByName,
        lockMethod: lockMethod,
      );

  /// Sätter tömningsfälten explicit (även till null, t.ex. vid ångra).
  Bin withEmptied(DateTime? at, int? by, String? byName) => Bin(
        id: id,
        name: name,
        lat: lat,
        lng: lng,
        areaId: areaId,
        areaName: areaName,
        status: status,
        statusUpdatedAt: statusUpdatedAt,
        lastEmptiedAt: at,
        lastEmptiedBy: by,
        lastEmptiedByName: byName,
        lockMethod: lockMethod,
      );
}

/// Läge
class Area {
  final int id;
  final String name;
  final List<int> binIds;

  const Area({required this.id, required this.name, this.binIds = const []});

  int get binCount => binIds.length;

  factory Area.fromJson(Map<String, dynamic> j) => Area(
        id: j['id'] as int,
        name: j['name'] as String,
        binIds: ((j['bin_ids'] as List?) ?? const []).cast<int>(),
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'bin_ids': binIds};
}

/// Personal
class Staff {
  final int id;
  final String name;
  final String username;
  final String role;
  final int? defaultAreaId;
  final String? defaultAreaName;

  const Staff({
    required this.id,
    required this.name,
    required this.username,
    required this.role,
    this.defaultAreaId,
    this.defaultAreaName,
  });

  factory Staff.fromJson(Map<String, dynamic> j) => Staff(
        id: j['id'] as int,
        name: j['name'] as String,
        username: j['username'] as String,
        role: (j['role'] as String?) ?? 'staff',
        defaultAreaId: j['default_area_id'] as int?,
        defaultAreaName: j['default_area_name'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'username': username,
        'role': role,
        'default_area_id': defaultAreaId,
        'default_area_name': defaultAreaName,
      };
}

/// Föreslagen tömningsordning.
class RoutePlan {
  final String provider;
  final List<int> order;
  final double distanceM;
  final double? durationS;
  final List<LatLng> geometry;
  final bool roadGeometry;
  final List<String> warnings;
  final DateTime createdAt;

  const RoutePlan({
    required this.provider,
    required this.order,
    required this.distanceM,
    required this.durationS,
    required this.geometry,
    required this.roadGeometry,
    required this.warnings,
    required this.createdAt,
  });

  factory RoutePlan.fromJson(Map<String, dynamic> j) => RoutePlan(
        provider: j['provider'] as String,
        order: (j['order'] as List).cast<int>(),
        distanceM: (j['distance_m'] as num).toDouble(),
        durationS: (j['duration_s'] as num?)?.toDouble(),
        geometry: (j['geometry'] as List)
            .map((p) => LatLng(((p as List)[0] as num).toDouble(), (p[1] as num).toDouble()))
            .toList(),
        roadGeometry: j['road_geometry'] as bool? ?? false,
        warnings: ((j['warnings'] as List?) ?? const []).cast<String>(),
        createdAt: _date(j['created_at']) ?? DateTime.now(),
      );

  Map<String, dynamic> toJson() => {
        'provider': provider,
        'order': order,
        'distance_m': distanceM,
        'duration_s': durationS,
        'geometry': geometry.map((p) => [p.latitude, p.longitude]).toList(),
        'road_geometry': roadGeometry,
        'warnings': warnings,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// En händelse som väntar på att skickas till servern.
class PendingOp {
  /// Klient-UUID. Servern använder det för att inte registrera samma händelse två gånger.
  final String id;
  final String type; // empty | undo_empty | status
  final int staffId;
  final int? binId;
  final DateTime at;
  final String? status;
  final String? targetId;

  /// Korgens tillstånd före händelsen – används för att kunna ångra lokalt.
  final Map<String, dynamic>? prevBin;
  final DateTime createdAt;

  /// Löpnummer i kön. Bestämmer i vilken ordning händelserna skickas. Telefonens
  /// klocka duger inte till det: den kan ställas bakåt, och då skulle ett ångra
  /// kunna skickas före sin tömning. 0 = köad av en äldre appversion.
  final int seq;

  /// Har appen försökt skicka händelsen minst en gång? Då kan den ha nått servern
  /// även om inget svar kom tillbaka, och den får inte bara strykas ur kön.
  final bool sent;

  const PendingOp({
    required this.id,
    required this.type,
    required this.staffId,
    required this.at,
    required this.createdAt,
    this.binId,
    this.status,
    this.targetId,
    this.prevBin,
    this.seq = 0,
    this.sent = false,
  });

  PendingOp copyWith({int? seq, bool? sent}) => PendingOp(
        id: id,
        type: type,
        staffId: staffId,
        at: at,
        createdAt: createdAt,
        binId: binId,
        status: status,
        targetId: targetId,
        prevBin: prevBin,
        seq: seq ?? this.seq,
        sent: sent ?? this.sent,
      );

  /// Köns ordning: löpnummer först. Händelser från äldre appversioner (utan
  /// löpnummer) hamnar först och sorteras sinsemellan på tiden de skapades.
  static int compareQueueOrder(PendingOp a, PendingOp b) {
    final c = a.seq.compareTo(b.seq);
    return c != 0 ? c : a.createdAt.compareTo(b.createdAt);
  }

  factory PendingOp.fromJson(Map<String, dynamic> j) => PendingOp(
        id: j['id'] as String,
        type: j['type'] as String,
        staffId: j['staff_id'] as int,
        binId: j['bin_id'] as int?,
        at: DateTime.parse(j['at'] as String),
        status: j['status'] as String?,
        targetId: j['target_id'] as String?,
        prevBin: (j['prev_bin'] as Map?)?.cast<String, dynamic>(),
        createdAt: DateTime.parse(j['created_at'] as String),
        seq: j['seq'] as int? ?? 0,
        // Saknas uppgiften (äldre appversion) vet vi inte – räkna med att den kan ha skickats.
        sent: j['sent'] as bool? ?? true,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'staff_id': staffId,
        'bin_id': binId,
        'at': at.toUtc().toIso8601String(),
        'status': status,
        'target_id': targetId,
        'prev_bin': prevBin,
        'created_at': createdAt.toUtc().toIso8601String(),
        'seq': seq,
        'sent': sent,
      };

  /// Det som skickas till /api/sync.
  Map<String, dynamic> toApi() => {
        'id': id,
        'type': type,
        'at': at.toUtc().toIso8601String(),
        if (binId != null) 'bin_id': binId,
        if (status != null) 'status': status,
        if (targetId != null) 'target_id': targetId,
      };
}

/// En rad i personalens historik.
class HistoryEntry {
  final String binName;
  final String? areaName;
  final DateTime emptiedAt;

  const HistoryEntry({required this.binName, required this.areaName, required this.emptiedAt});

  factory HistoryEntry.fromJson(Map<String, dynamic> j) => HistoryEntry(
        binName: j['bin_name'] as String,
        areaName: j['area_name'] as String?,
        emptiedAt: DateTime.parse(j['emptied_at'] as String),
      );
}
