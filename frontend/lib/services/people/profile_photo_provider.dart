import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Successful self-profile updates override directory snapshots in this session.
final profilePhotoProvider =
    NotifierProvider<ProfilePhotos, Map<int, ({String? url, int revision})>>(
      ProfilePhotos.new,
    );

class ProfilePhotos extends Notifier<Map<int, ({String? url, int revision})>> {
  @override
  Map<int, ({String? url, int revision})> build() => {};

  void update(Map<String, dynamic> user) {
    final id = int.tryParse('${user['id']}');
    if (id == null || !user.containsKey('avatar')) return;
    state = {
      ...state,
      id: (
        url: user['avatar']?.toString(),
        revision: DateTime.now().microsecondsSinceEpoch,
      ),
    };
  }

  void clear() => state = {};
}
