class CustomerModel {
  final String id;
  final String ownerId;
  final String? userId; // Linked user account UID
  final String name;
  final String phone;
  final String? username;
  final String? password;
  final String address;
  final double morningQuota;
  final double eveningQuota;
  final double milkRate;
  final DateTime joiningDate;
  final String status; // 'active', 'paused', 'inactive'
  final double currentBalance; // Positive = customer owes money; Negative = advance paid
  final String notes;
  final DateTime createdAt;
  final DateTime updatedAt;

  CustomerModel({
    required this.id,
    required this.ownerId,
    this.userId,
    required this.name,
    required this.phone,
    this.username,
    this.password,
    this.address = '',
    this.morningQuota = 1.0,
    this.eveningQuota = 1.0,
    this.milkRate = 60.0,
    required this.joiningDate,
    this.status = 'active',
    this.currentBalance = 0.0,
    this.notes = '',
    required this.createdAt,
    required this.updatedAt,
  });

  double get dailyTotalQuota => morningQuota + eveningQuota;
  bool get isActive => status == 'active';
  bool get isPaused => status == 'paused';
  bool get isInactive => status == 'inactive';

  static DateTime _parseDate(dynamic val) {
    if (val is DateTime) return val;
    if (val is String) return DateTime.tryParse(val) ?? DateTime.now();
    try {
      if (val != null) return (val as dynamic).toDate() as DateTime;
    } catch (_) {}
    return DateTime.now();
  }

  factory CustomerModel.fromMap(Map<String, dynamic> map, String id) {
    return CustomerModel(
      id: id,
      ownerId: (map['ownerId'] ?? '').toString(),
      userId: map['userId']?.toString(),
      name: (map['name'] ?? '').toString(),
      phone: (map['phone'] ?? '').toString(),
      username: map['username']?.toString(),
      password: map['password']?.toString(),
      address: (map['address'] ?? '').toString(),
      morningQuota: (map['morningQuota'] ?? 1.0).toDouble(),
      eveningQuota: (map['eveningQuota'] ?? 1.0).toDouble(),
      milkRate: (map['milkRate'] ?? 60.0).toDouble(),
      joiningDate: _parseDate(map['joiningDate']),
      status: (map['status'] ?? 'active').toString(),
      currentBalance: (map['currentBalance'] ?? 0.0).toDouble(),
      notes: (map['notes'] ?? '').toString(),
      createdAt: _parseDate(map['createdAt']),
      updatedAt: _parseDate(map['updatedAt']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'ownerId': ownerId,
      'userId': userId,
      'name': name,
      'phone': phone,
      'username': username,
      'password': password,
      'address': address,
      'morningQuota': morningQuota,
      'eveningQuota': eveningQuota,
      'milkRate': milkRate,
      'joiningDate': joiningDate,
      'status': status,
      'currentBalance': currentBalance,
      'notes': notes,
      'createdAt': createdAt,
      'updatedAt': updatedAt,
    };
  }

  CustomerModel copyWith({
    String? id,
    String? ownerId,
    String? userId,
    String? name,
    String? phone,
    String? username,
    String? password,
    String? address,
    double? morningQuota,
    double? eveningQuota,
    double? milkRate,
    DateTime? joiningDate,
    String? status,
    double? currentBalance,
    String? notes,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return CustomerModel(
      id: id ?? this.id,
      ownerId: ownerId ?? this.ownerId,
      userId: userId ?? this.userId,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      username: username ?? this.username,
      password: password ?? this.password,
      address: address ?? this.address,
      morningQuota: morningQuota ?? this.morningQuota,
      eveningQuota: eveningQuota ?? this.eveningQuota,
      milkRate: milkRate ?? this.milkRate,
      joiningDate: joiningDate ?? this.joiningDate,
      status: status ?? this.status,
      currentBalance: currentBalance ?? this.currentBalance,
      notes: notes ?? this.notes,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CustomerModel && runtimeType == other.runtimeType && id == other.id);

  @override
  int get hashCode => id.hashCode;
}
