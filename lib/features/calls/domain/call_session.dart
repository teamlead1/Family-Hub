/// WebRTC call signaling session matching `public.call_sessions`.
class CallSession {
  const CallSession({
    required this.id,
    required this.circleId,
    required this.callerId,
    required this.calleeId,
    required this.callType,
    required this.status,
    this.offer,
    this.answer,
    required this.createdAt,
    this.endedAt,
  });

  final String id;
  final String circleId;
  final String callerId;
  final String calleeId;
  final String callType; // 'audio' | 'video'
  final String status; // 'ringing' | 'connected' | 'ended' | 'declined' | 'missed'
  final Map<String, dynamic>? offer;
  final Map<String, dynamic>? answer;
  final DateTime createdAt;
  final DateTime? endedAt;

  bool get isVideo => callType == 'video';
  bool get isRinging => status == 'ringing';
  bool get isConnected => status == 'connected';
  bool get isTerminal =>
      status == 'ended' || status == 'declined' || status == 'missed';

  factory CallSession.fromMap(Map<String, dynamic> map) {
    return CallSession(
      id: map['id'] as String,
      circleId: map['circle_id'] as String,
      callerId: map['caller_id'] as String,
      calleeId: map['callee_id'] as String,
      callType: map['call_type'] as String,
      status: (map['status'] as String?) ?? 'ringing',
      offer: map['offer'] is Map
          ? Map<String, dynamic>.from(map['offer'] as Map)
          : null,
      answer: map['answer'] is Map
          ? Map<String, dynamic>.from(map['answer'] as Map)
          : null,
      createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
      endedAt: map['ended_at'] != null
          ? DateTime.parse(map['ended_at'] as String).toLocal()
          : null,
    );
  }

  factory CallSession.fromJson(Map<String, dynamic> json) =>
      CallSession.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'circle_id': circleId,
      'caller_id': callerId,
      'callee_id': calleeId,
      'call_type': callType,
      'status': status,
      'offer': offer,
      'answer': answer,
      'created_at': createdAt.toUtc().toIso8601String(),
      'ended_at': endedAt?.toUtc().toIso8601String(),
    };
  }
}

/// WebRTC ICE candidate row matching `public.call_ice_candidates`.
class CallIceCandidate {
  const CallIceCandidate({
    required this.id,
    required this.callId,
    required this.senderId,
    required this.candidate,
    required this.createdAt,
  });

  final String id;
  final String callId;
  final String senderId;
  final Map<String, dynamic> candidate;
  final DateTime createdAt;

  factory CallIceCandidate.fromMap(Map<String, dynamic> map) {
    return CallIceCandidate(
      id: map['id'] as String,
      callId: map['call_id'] as String,
      senderId: map['sender_id'] as String,
      candidate: Map<String, dynamic>.from(map['candidate'] as Map),
      createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    );
  }
}
