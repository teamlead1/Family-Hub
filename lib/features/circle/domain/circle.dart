import '../../auth/domain/profile.dart';

/// Family circle model matching `public.circles`.
class Circle {
  const Circle({
    required this.id,
    required this.name,
    required this.inviteCode,
    required this.createdBy,
    required this.createdAt,
    this.description,
    this.avatarUrl,
  });

  final String id;
  final String name;
  final String inviteCode;
  final String createdBy;
  final DateTime createdAt;
  final String? description;
  final String? avatarUrl;

  Circle copyWith({
    String? name,
    String? description,
    String? avatarUrl,
    bool clearDescription = false,
    bool clearAvatarUrl = false,
  }) {
    return Circle(
      id: id,
      name: name ?? this.name,
      inviteCode: inviteCode,
      createdBy: createdBy,
      createdAt: createdAt,
      description: clearDescription ? null : (description ?? this.description),
      avatarUrl: clearAvatarUrl ? null : (avatarUrl ?? this.avatarUrl),
    );
  }

  factory Circle.fromMap(Map<String, dynamic> map) {
    return Circle(
      id: map['id'] as String,
      name: map['name'] as String,
      inviteCode: map['invite_code'] as String,
      createdBy: map['created_by'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
      description: map['description'] as String?,
      avatarUrl: map['avatar_url'] as String?,
    );
  }

  factory Circle.fromJson(Map<String, dynamic> json) => Circle.fromMap(json);
}

/// Circle membership joined with the member's [Profile].
class CircleMember {
  const CircleMember({
    required this.circleId,
    required this.userId,
    required this.role,
    required this.joinedAt,
    required this.profile,
  });

  final String circleId;
  final String userId;
  final String role;
  final DateTime joinedAt;
  final Profile profile;

  factory CircleMember.fromMap(Map<String, dynamic> map) {
    final profileMap = map['profiles'] as Map<String, dynamic>?;
    return CircleMember(
      circleId: map['circle_id'] as String,
      userId: map['user_id'] as String,
      role: (map['role'] as String?) ?? 'member',
      joinedAt: DateTime.parse(map['joined_at'] as String),
      profile: profileMap != null
          ? Profile.fromMap(profileMap)
          : Profile(id: map['user_id'] as String, displayName: 'Member'),
    );
  }

  factory CircleMember.fromJson(Map<String, dynamic> json) =>
      CircleMember.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'circle_id': circleId,
      'user_id': userId,
      'role': role,
      'joined_at': joinedAt.toUtc().toIso8601String(),
      'profiles': profile.toJson(),
    };
  }
}
