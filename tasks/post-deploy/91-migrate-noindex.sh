#!/bin/sh
set -eu

for phase in migrate cleanup; do
	cursor=0
	while :; do
		result=$(GPCH_NOINDEX_PHASE="$phase" GPCH_NOINDEX_CURSOR="$cursor" wp eval-file - <<'PHP'
<?php
global $wpdb;

$phase = getenv( 'GPCH_NOINDEX_PHASE' );
$cursor = getenv( 'GPCH_NOINDEX_CURSOR' );
if ( ! in_array( $phase, [ 'migrate', 'cleanup' ], true ) || ! ctype_digit( $cursor ) ) {
	WP_CLI::error( 'Invalid noindex migration batch parameters.' );
}
$last_id = (int) $cursor;
$migrated = 0;
if ( 'migrate' === $phase ) {
	$post_ids = $wpdb->get_col(
		$wpdb->prepare(
			"SELECT DISTINCT p.ID FROM {$wpdb->posts} p
			INNER JOIN {$wpdb->postmeta} pm ON pm.post_id = p.ID
			WHERE p.ID > %d AND p.post_type <> 'revision' AND pm.meta_key = %s
			ORDER BY p.ID LIMIT 100",
			$last_id,
			'setting_noindex'
		)
	);
	if ( $wpdb->last_error ) {
		WP_CLI::error( 'Noindex migration query failed: ' . $wpdb->last_error );
	}

	foreach ( $post_ids as $post_id ) {
		$post_id = (int) $post_id;
		$last_id = $post_id;
		if ( ! get_post_meta( $post_id, 'setting_noindex', true ) ) {
			continue;
		}

		if ( ! get_post_meta( $post_id, 'ep_exclude_from_search', true ) ) {
			if ( false === update_post_meta( $post_id, 'ep_exclude_from_search', '1' )
				|| ! get_post_meta( $post_id, 'ep_exclude_from_search', true ) ) {
				WP_CLI::error( "Noindex migration could not enable the replacement setting for post {$post_id}." );
			}
		}

		if ( metadata_exists( 'post', $post_id, '_setting_noindex' )
			&& ! delete_post_meta( $post_id, '_setting_noindex' ) ) {
			WP_CLI::error( "Noindex migration could not remove the ACF reference for post {$post_id}." );
		}
		if ( ! delete_post_meta( $post_id, 'setting_noindex' ) ) {
			WP_CLI::error( "Noindex migration could not remove the legacy setting for post {$post_id}." );
		}
		++$migrated;
	}
	WP_CLI::log( "Migrated noindex settings for {$migrated} posts in this batch." );
} else {
	$cleaned = 0;
	$post_ids = $wpdb->get_col(
		$wpdb->prepare(
			"SELECT DISTINCT post_id FROM {$wpdb->postmeta}
			WHERE post_id > %d AND meta_key IN (%s, %s)
			ORDER BY post_id LIMIT 100",
			$last_id,
			'setting_noindex',
			'_setting_noindex'
		)
	);
	if ( $wpdb->last_error ) {
		WP_CLI::error( 'Noindex cleanup query failed: ' . $wpdb->last_error );
	}

	foreach ( $post_ids as $post_id ) {
		$post_id = (int) $post_id;
		$last_id = $post_id;
		$post_type = get_post_type( $post_id );
		if ( $post_type && 'revision' !== $post_type && get_post_meta( $post_id, 'setting_noindex', true ) ) {
			WP_CLI::error( "Noindex cleanup found an unmigrated enabled setting for post {$post_id}; rerun the task." );
		}

		foreach ( [ '_setting_noindex', 'setting_noindex' ] as $key ) {
			if ( metadata_exists( 'post', $post_id, $key )
				&& ! delete_metadata( 'post', $post_id, $key ) ) {
				WP_CLI::error( "Noindex cleanup could not remove {$key} for post {$post_id}." );
			}
		}
		++$cleaned;
	}
	WP_CLI::log( "Cleaned legacy metadata for {$cleaned} post IDs in this batch." );
	if ( ! $post_ids ) {
		$remaining = $wpdb->get_var(
			$wpdb->prepare(
				"SELECT COUNT(*) FROM {$wpdb->postmeta} WHERE meta_key IN (%s, %s)",
				'setting_noindex',
				'_setting_noindex'
			)
		);
		if ( $wpdb->last_error ) {
			WP_CLI::error( 'Noindex cleanup verification failed: ' . $wpdb->last_error );
		}
		if ( (int) $remaining > 0 ) {
			WP_CLI::error( "Noindex cleanup left {$remaining} metadata rows; inspect them and rerun the task." );
		}
	}
}

WP_CLI::log( "GPCH_NOINDEX_CURSOR:{$last_id}" );
PHP
		)
		printf '%s\n' "$result" | awk '!/^GPCH_NOINDEX_CURSOR:[0-9]+$/'
		next_cursor=$(printf '%s\n' "$result" | awk -F: '
			/^GPCH_NOINDEX_CURSOR:[0-9]+$/ { count++; value = $2 }
			END { if (count != 1) exit 1; print value }
		') || {
			echo "Noindex $phase batch did not return a valid cursor." >&2
			exit 1
		}
		if [ "$next_cursor" = "$cursor" ]; then
			break
		fi
		cursor=$next_cursor
	done
done
echo "Noindex migration and cleanup completed."
