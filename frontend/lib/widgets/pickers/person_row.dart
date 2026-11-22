import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config/api_config.dart';
import '../../services/people/profile_photo_provider.dart';
import '../../theme/defensys_tokens.dart';

int? personId(Map<String, dynamic> person) => int.tryParse('${person['id']}');

String personName(Map<String, dynamic> person) {
  for (final key in ['name', 'full_name', 'username']) {
    final value = person[key]?.toString().trim();
    if (value != null && value.isNotEmpty) return value;
  }
  return 'Person';
}

String? personDetails(Map<String, dynamic> person) {
  final parts = <String>[
    if ('${person['username'] ?? ''}'.trim().isNotEmpty)
      '${person['username']}',
    if ('${person['section'] ?? ''}'.trim().isNotEmpty) '${person['section']}',
    if ('${person['institution'] ?? ''}'.trim().isNotEmpty)
      '${person['institution']}',
  ];
  final capacity = person['capacity'];
  if (capacity is Map &&
      capacity['active_count'] != null &&
      capacity['effective_limit'] != null) {
    parts.add(
      '${capacity['active_count']}/${capacity['effective_limit']} active teams',
    );
  }
  return parts.isEmpty ? null : parts.join(' · ');
}

class PersonAvatar extends StatelessWidget {
  const PersonAvatar({super.key, required this.person, this.size = 32});
  final Map<String, dynamic> person;
  final double size;

  @override
  Widget build(BuildContext context) {
    // Rows also work in standalone previews. In the app, subscribe to successful
    // photo updates without mixing external evaluator IDs with user account IDs.
    if (person['institution'] != null ||
        person['is_external'] == true ||
        context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() ==
            null) {
      return _avatar(context, null);
    }
    return Consumer(
      builder: (context, ref, _) => _avatar(
        context,
        ref.watch(
          profilePhotoProvider.select((photos) => photos[personId(person)]),
        ),
      ),
    );
  }

  Widget _avatar(
    BuildContext context,
    ({String? url, int revision})? override,
  ) {
    final avatar = (override == null ? person['avatar'] : override.url)
        ?.toString()
        .trim();
    final words = personName(
      person,
    ).split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final initials =
        words.take(1).map((s) => s.characters.first).join() +
        (words.length > 1 ? words.last.characters.first : '');
    final fallback = Center(
      child: Text(
        initials.toUpperCase(),
        style: TextStyle(
          fontFamily: DefensysTokens.fontFamilyInter,
          fontSize: size * .36,
          fontWeight: FontWeight.w600,
          color: DefensysTokens.textSecondaryOf(context),
        ),
      ),
    );
    var url = avatar == null || avatar.isEmpty
        ? null
        : ApiConfig.publicMediaUrl(avatar);
    if (url != null && override != null) {
      final uri = Uri.parse(url);
      url = uri
          .replace(
            queryParameters: {
              ...uri.queryParameters,
              'v': '${override.revision}',
            },
          )
          .toString();
    }
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: DefensysTokens.surfaceHigherOf(context),
        ),
        child: url == null
            ? fallback
            : Image.network(
                url,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback,
                loadingBuilder: (_, child, progress) =>
                    progress == null ? child : fallback,
              ),
      ),
    );
  }
}

class PersonRow extends StatelessWidget {
  const PersonRow({
    super.key,
    required this.person,
    this.detail,
    this.compact = false,
  });
  final Map<String, dynamic> person;
  final String? detail;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final subtitle = detail ?? personDetails(person);
    return Row(
      children: [
        PersonAvatar(person: person, size: compact ? 24 : 32),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                personName(person),
                maxLines: compact ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: DefensysTokens.fontFamilyInter,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: DefensysTokens.textPrimaryOf(context),
                ),
              ),
              if (!compact && subtitle != null && subtitle.isNotEmpty)
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: DefensysTokens.fontFamilyInter,
                    fontSize: 11,
                    color: DefensysTokens.textSecondaryOf(context),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
