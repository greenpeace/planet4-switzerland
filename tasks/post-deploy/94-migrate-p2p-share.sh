#!/bin/sh
set -eu

wp eval-file - <<'PHP'
<?php
global $wpdb;

$old_name = 'planet4-gpch-plugin-blocks/p2p-share';
$new_name = 'planet4-child-theme-switzerland/p2p-share';

if ( ! WP_Block_Type_Registry::get_instance()->is_registered( $new_name ) ) {
	WP_CLI::error( 'The theme P2P Share block is not registered; refusing to migrate content.' );
}

$migrate_blocks = function ( &$blocks ) use ( &$migrate_blocks, $old_name, $new_name ) {
	$count = 0;
	foreach ( $blocks as &$block ) {
		if ( $block['blockName'] === $old_name ) {
			$block['blockName'] = $new_name;
			++$count;
		}
		if ( ! empty( $block['innerBlocks'] ) ) {
			$count += $migrate_blocks( $block['innerBlocks'] );
		}
	}
	return $count;
};

$last_id = 0;
$posts_changed = 0;
$blocks_changed = 0;
do {
	$posts = $wpdb->get_results(
		$wpdb->prepare(
			"SELECT ID, post_content FROM {$wpdb->posts} WHERE ID > %d AND post_content LIKE %s ORDER BY ID LIMIT 100",
			$last_id,
			'%' . $wpdb->esc_like( $old_name ) . '%'
		)
	);
	if ( $wpdb->last_error ) {
		WP_CLI::error( 'P2P migration query failed: ' . $wpdb->last_error );
	}
	foreach ( $posts as $post ) {
		$last_id = (int) $post->ID;
		$blocks = parse_blocks( $post->post_content );
		$count = $migrate_blocks( $blocks );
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
			WP_CLI::error( "P2P migration failed for post {$post->ID}: content changed concurrently or database update failed. " . $wpdb->last_error );
		}
		clean_post_cache( $post->ID );
		++$posts_changed;
		$blocks_changed += $count;
	}
} while ( count( $posts ) === 100 );

WP_CLI::success( "Migrated {$blocks_changed} P2P blocks in {$posts_changed} posts, revisions or reusable content items." );
PHP
