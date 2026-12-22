#!/bin/sh
set -eu

wp eval-file - <<'PHP'
<?php
global $wpdb;

$old_name = 'acf/p4-gpch-block-gpch-events';
$new_name = 'planet4-child-theme-switzerland/events';

if ( ! WP_Block_Type_Registry::get_instance()->is_registered( $new_name ) ) {
	WP_CLI::error( 'The theme Events block is not registered; refusing to migrate content.' );
}

$plain_text = function ( $value, $post_id ) {
	$value = preg_replace( '/<(?:br|\/(?:p|div|li|h[1-6]|blockquote))\b[^>]*>/i', ' ', $value );
	$value = html_entity_decode( wp_strip_all_tags( $value ), ENT_QUOTES | ENT_HTML5, 'UTF-8' );
	$value = preg_replace( '/[\s\x{00a0}]+/u', ' ', $value );
	if ( null === $value ) {
		WP_CLI::error( "Invalid Events empty-state text in post {$post_id}; migration stopped." );
	}
	return trim( $value );
};

$migrate_blocks = function ( &$blocks, $post_id, $is_revision, &$removed ) use ( &$migrate_blocks, $old_name, $new_name, $plain_text ) {
	$count = 0;
	foreach ( $blocks as &$block ) {
		if ( $block['blockName'] === $old_name ) {
			$attrs = $block['attrs'] ?? [];
			if ( [] === $attrs && '' === $block['innerHTML'] && [] === $block['innerBlocks'] ) {
				$block['blockName'] = null;
				$block['innerContent'] = [];
				++$removed;
				++$count;
				continue;
			}
			if ( ! isset( $attrs['data'] ) || ! is_array( $attrs['data'] ) ) {
				if ( $is_revision ) {
					return null;
				}
				WP_CLI::error( "Events block in post {$post_id} has no embedded ACF data; migration stopped." );
			}
			$data = $attrs['data'];
			$scalar = function ( $key, $default ) use ( $data, $post_id ) {
				$value = $data[ $key ] ?? $default;
				if ( ! is_scalar( $value ) ) {
					WP_CLI::error( "Invalid Events field {$key} in post {$post_id}; migration stopped." );
				}
				return $value;
			};
			$ids = function ( $key ) use ( $data, $post_id ) {
				$value = $data[ $key ] ?? [];
				if ( false === $value || '' === $value || null === $value ) {
					return [];
				}
				if ( ! is_array( $value ) ) {
					WP_CLI::error( "Invalid Events field {$key} in post {$post_id}; migration stopped." );
				}
				$result = [];
				foreach ( $value as $id ) {
					if ( ! ( is_int( $id ) || is_string( $id ) ) || ! ctype_digit( (string) $id ) || (int) $id < 1 ) {
						WP_CLI::error( "Invalid Events ID in {$key} in post {$post_id}; migration stopped." );
					}
					$result[] = (int) $id;
				}
				return $result;
			};
			$count_value = $scalar( 'event_count', 4 );
			if ( '' !== (string) $count_value && ! preg_match( '/^-?\d+$/D', (string) $count_value ) ) {
				WP_CLI::error( "Invalid Events field event_count in post {$post_id}; migration stopped." );
			}
			$display = (string) $scalar( 'display', 'upcoming' );
			$order = (string) $scalar( 'order', 'asc' );
			$ignore = $scalar( 'ignore_tags', 'false' );
			if ( ! in_array( $display, [ 'upcoming', 'past', 'all' ], true )
				|| ! in_array( strtolower( $order ), [ 'asc', 'desc' ], true )
				|| ! in_array( $ignore, [ 'true', 'false', true, false ], true ) ) {
				WP_CLI::error( "Invalid Events display, order or ignore_tags in post {$post_id}; migration stopped." );
			}
			unset( $attrs['id'], $attrs['name'], $attrs['data'], $attrs['mode'] );
			$block['blockName'] = $new_name;
			$block['attrs'] = array_merge( $attrs, [
				'title'        => (string) $scalar( 'title', '' ),
				'eventCount'   => (int) $count_value,
				'display'      => $display,
				'order'        => $order,
				'tags'         => $ids( 'tags' ),
				'ignoreTags'   => 'true' === $ignore || true === $ignore,
				'selectPosts'  => $ids( 'select_posts' ),
				'noEventsText' => $plain_text( (string) $scalar( 'no_events_text', '' ), $post_id ),
				'noEventsTextIsPlain' => true,
			] );
			++$count;
		} elseif ( $block['blockName'] === $new_name && isset( $block['attrs']['noEventsText'] ) && empty( $block['attrs']['noEventsTextIsPlain'] ) ) {
			if ( ! is_string( $block['attrs']['noEventsText'] ) ) {
				WP_CLI::error( "Invalid Events empty-state text in post {$post_id}; migration stopped." );
			}
			$block['attrs']['noEventsText'] = $plain_text( $block['attrs']['noEventsText'], $post_id );
			$block['attrs']['noEventsTextIsPlain'] = true;
			++$count;
		}
		if ( ! empty( $block['innerBlocks'] ) ) {
			$inner_count = $migrate_blocks( $block['innerBlocks'], $post_id, $is_revision, $removed );
			if ( null === $inner_count ) {
				return null;
			}
			$count += $inner_count;
		}
	}
	return $count;
};

$last_id = 0;
$posts_changed = 0;
$blocks_changed = 0;
$empty_blocks_removed = 0;
$revisions_skipped = 0;
do {
	$posts = $wpdb->get_results(
		$wpdb->prepare(
			"SELECT ID, post_type, post_parent, post_content FROM {$wpdb->posts} WHERE ID > %d AND (post_content LIKE %s OR post_content LIKE %s) ORDER BY ID LIMIT 100",
			$last_id,
			'%' . $wpdb->esc_like( $old_name ) . '%',
			'%' . $wpdb->esc_like( $new_name ) . '%'
		)
	);
	if ( $wpdb->last_error ) {
		WP_CLI::error( 'Events migration query failed: ' . $wpdb->last_error );
	}
	foreach ( $posts as $post ) {
		$last_id = (int) $post->ID;
		$blocks = parse_blocks( $post->post_content );
		$removed = 0;
		$count = $migrate_blocks( $blocks, $post->ID, 'revision' === $post->post_type, $removed );
		if ( null === $count ) {
			WP_CLI::warning( "Skipped revision {$post->ID} (parent {$post->post_parent}): Events block has no embedded ACF data; revision left unchanged." );
			++$revisions_skipped;
			continue;
		}
		if ( ! $count ) {
			continue;
		}
		$content = serialize_blocks( $blocks );
		$updated = $wpdb->query(
			$wpdb->prepare(
				"UPDATE {$wpdb->posts} SET post_content = %s WHERE ID = %d AND BINARY post_content = BINARY %s",
				$content,
				$post->ID,
				$post->post_content
			)
		);
		if ( 1 !== $updated ) {
			WP_CLI::error( "Events migration failed for post {$post->ID}: content changed concurrently or database update failed. " . $wpdb->last_error );
		}
		clean_post_cache( $post->ID );
		++$posts_changed;
		$blocks_changed += $count - $removed;
		$empty_blocks_removed += $removed;
	}
} while ( count( $posts ) === 100 );

WP_CLI::success( "Updated {$posts_changed} posts, revisions or reusable content items; migrated {$blocks_changed} Events blocks." );
WP_CLI::log( "Removed {$empty_blocks_removed} empty Events blocks." );
if ( $revisions_skipped ) {
	WP_CLI::warning( "Revisions skipped due to missing ACF data: {$revisions_skipped}. Restoring them may reintroduce the unsupported Events block." );
}
PHP
