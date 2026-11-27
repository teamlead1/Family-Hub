/// User profile model matching `public.profiles`.
class Profile {
  const Profile({
    required this.id,
    required this.displayName,
    this.avatarUrl,
    this.fcmToken,
  });

  final String id;
  final String displayName;
  final String? avatarUrl;
  final String? fcmToken;

  factory Profile.fromMap(Map<String, dynamic> map) {
    return Profile(
      id: map['id'] as String,
      displayName: (map['display_name'] as String?) ?? '',
      avatarUrl: map['avatar_url'] as String?,
      fcmToken: map['fcm_token'] as String?,
    );
  }

  factory Profile.fromJson(Map<String, dynamic> json) => Profile.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'display_name': displayName,
      'avatar_url': avatarUrl,
      'fcm_token': fcmToken,
    };
  }
}
