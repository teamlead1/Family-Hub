/// User profile model matching `public.profiles`.
class Profile {
  const Profile({
    required this.id,
    required this.displayName,
    this.avatarUrl,
    this.phone,
    this.fcmToken,
    this.publicKey,
    this.encryptedPrivateKey,
    this.keySalt,
    this.keyNonce,
  });

  final String id;
  final String displayName;
  final String? avatarUrl;
  final String? phone;
  final String? fcmToken;
  final String? publicKey;
  final String? encryptedPrivateKey;
  final String? keySalt;
  final String? keyNonce;

  bool get hasRecoveryPinBackup =>
      (encryptedPrivateKey?.trim().isNotEmpty ?? false) &&
      (keySalt?.trim().isNotEmpty ?? false) &&
      (keyNonce?.trim().isNotEmpty ?? false);

  factory Profile.fromMap(Map<String, dynamic> map) {
    return Profile(
      id: map['id'] as String,
      displayName: (map['display_name'] as String?) ?? '',
      avatarUrl: map['avatar_url'] as String?,
      phone: map['phone'] as String?,
      fcmToken: map['fcm_token'] as String?,
      publicKey: map['public_key'] as String?,
      encryptedPrivateKey: map['encrypted_private_key'] as String?,
      keySalt: map['key_salt'] as String?,
      keyNonce: map['key_nonce'] as String?,
    );
  }

  factory Profile.fromJson(Map<String, dynamic> json) => Profile.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'display_name': displayName,
      'avatar_url': avatarUrl,
      'phone': phone,
      'fcm_token': fcmToken,
      'public_key': publicKey,
      'encrypted_private_key': encryptedPrivateKey,
      'key_salt': keySalt,
      'key_nonce': keyNonce,
    };
  }
}
