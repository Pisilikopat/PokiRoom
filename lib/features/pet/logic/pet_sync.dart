// lib/features/pet/logic/pet_sync.dart

import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/pet_state.dart';

typedef OnPetRemoteUpdate = void Function(PetState state);
typedef OnPetEffectReceived = void Function(
    String effectType, String fromUserId);

class PetSync {
  PetSync({
    required this.roomId,
    required this.myId,
    required this.onRemoteUpdate,
    required this.onEffectReceived,
    SupabaseClient? client,
  }) : _db = client ?? Supabase.instance.client {
    _init();
  }

  final String roomId;
  final String myId;
  final OnPetRemoteUpdate onRemoteUpdate;
  final OnPetEffectReceived onEffectReceived;
  final SupabaseClient _db;

  RealtimeChannel? _channel;
  bool _disposed = false;

  void _init() {
    _channel = _db.channel('pet_room_$roomId');

    // 1) Postgres changes: room_pets satırı güncellendiğinde
    _channel?.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: 'public',
      table: 'room_pets',
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: 'room_id',
        value: roomId,
      ),
      callback: (payload) {
        if (_disposed) return;
        final record = payload.newRecord;
        if (record.isNotEmpty) {
          try {
            final state = PetState.fromMap(record);
            onRemoteUpdate(state);
          } catch (_) {}
        }
      },
    );

    // 2) Broadcast: Anlık görsel efektler (uçuşan kalpler, yemek saçılması, miyav balonu)
    _channel?.onBroadcast(
      event: 'pet_effect',
      callback: (payload) {
        if (_disposed) return;
        final data = unwrapBroadcastPayload(payload);
        final from = data['from'] as String?;
        final effect = data['effect'] as String?;
        if (from != null && from != myId && effect != null) {
          onEffectReceived(effect, from);
        }
      },
    );

    _channel?.subscribe();
  }

  static Map<String, dynamic> unwrapBroadcastPayload(
    Map<String, dynamic> payload,
  ) {
    final nested = payload['payload'];
    if (nested is Map) {
      return nested.cast<String, dynamic>();
    }
    return payload;
  }

  /// Karşı tarafa anlık efekt fırlat
  void sendEffect(String effectType) {
    if (_disposed || _channel == null) return;
    _channel!
        .sendBroadcastMessage(
          event: 'pet_effect',
          payload: {
            'effect': effectType,
            'from': myId,
          },
        )
        .then<void>((_) {}, onError: (_) {});
  }

  void dispose() {
    _disposed = true;
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      _db.removeChannel(ch);
    }
  }
}
