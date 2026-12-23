#!/bin/sh
set -eu

wp eval-file - <<'PHP'
<?php
global $wpdb;

$old_name = 'acf/p4-gpch-block-action-divider';
$new_name = 'planet4-child-theme-switzerland/action-divider';

if ( ! WP_Block_Type_Registry::get_instance()->is_registered( $new_name ) ) {
	WP_CLI::error( 'The theme Action Divider block is not registered; refusing to migrate content.' );
}

$migrate_blocks = function ( &$blocks, $post_id, $is_revision, &$removed ) use ( &$migrate_blocks, $old_name, $new_name ) {
	$count = 0;
	foreach ( $blocks as &$block ) {
		if ( $block['blockName'] === $old_name ) {
			if ( [] === $block['attrs'] && '' === $block['innerHTML'] && [] === $block['innerBlocks'] ) {
				// Serialize this empty block as nothing, preserving its parent's inner-block placeholders.
				$block['blockName'] = null;
				$block['innerContent'] = [];
				++$removed;
				++$count;
				continue;
			}
			$attrs = $block['attrs'] ?? [];
			if ( ! isset( $attrs['data'] ) || ! is_array( $attrs['data'] ) ) {
				if ( $is_revision ) {
					return null;
				}
				WP_CLI::error( "Action Divider in post {$post_id} has no embedded ACF data; migration stopped." );
			}
			$data = $attrs['data'];
			$group = isset( $data['cta_question_group'] ) && is_array( $data['cta_question_group'] )
				? $data['cta_question_group'] : [];
			$read = function ( $name, $default, $grouped = false ) use ( $data, $group, $post_id ) {
				$key = $grouped ? 'cta_question_group_' . $name : $name;
				$value = $data[ $key ] ?? ( $grouped ? ( $group[ $name ] ?? $default ) : $default );
				if ( ! is_scalar( $value ) && null !== $value ) {
					WP_CLI::error( "Invalid Action Divider field {$key} in post {$post_id}; migration stopped." );
				}
				return null === $value ? $default : $value;
			};
			$link = $data['action_link'] ?? [];
			if ( '' === $link || false === $link || null === $link ) {
				$link = [];
			}
			if ( ! is_array( $link ) ) {
				WP_CLI::error( "Invalid Action Divider action_link in post {$post_id}; migration stopped." );
			}
			foreach ( [ 'url', 'title', 'target' ] as $key ) {
				if ( isset( $link[ $key ] ) && ! is_string( $link[ $key ] ) ) {
					WP_CLI::error( "Invalid Action Divider action_link {$key} in post {$post_id}; migration stopped." );
				}
			}
			$link = array_merge( [ 'url' => '', 'title' => '', 'target' => '' ], $link );
			$form_id = $read( 'no_form_id', '', true );
			if ( '' !== (string) $form_id && ( ! ctype_digit( (string) $form_id ) || (int) $form_id > 9999999 ) ) {
				WP_CLI::error( "Invalid Action Divider form ID in post {$post_id}; migration stopped." );
			}
			$show_question = $read( 'cta_with_question', false );
			$show_feedback = $read( 'show_feedback_form', false, true );
			foreach ( [ 'cta_with_question' => $show_question, 'show_feedback_form' => $show_feedback ] as $key => $value ) {
				if ( ! in_array( $value, [ true, false, 1, 0, '1', '0', '' ], true ) ) {
					WP_CLI::error( "Invalid Action Divider field {$key} in post {$post_id}; migration stopped." );
				}
			}
			unset( $attrs['id'], $attrs['name'], $attrs['data'], $attrs['mode'] );
			$block['blockName'] = $new_name;
			$block['attrs'] = array_merge( $attrs, [
				'text'             => (string) $read( 'text', 'Unsere Arbeit wird durch Spenden ermöglicht.' ),
				'actionLink'       => $link,
				'icon'             => (string) $read( 'icon', 'no-icon' ),
				'showQuestion'     => (bool) $show_question,
				'question'         => (string) $read( 'cta_question', '', true ),
				'yesText'          => (string) $read( 'button_yes_text', '', true ),
				'noText'           => (string) $read( 'button_no_text', 'No', true ),
				'negativeText'     => (string) $read( 'no_text', '', true ),
				'showFeedbackForm' => (bool) $show_feedback,
				'formId'           => (int) $form_id,
			] );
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
			"SELECT ID, post_type, post_parent, post_content FROM {$wpdb->posts} WHERE ID > %d AND post_content LIKE %s ORDER BY ID LIMIT 100",
			$last_id,
			'%' . $wpdb->esc_like( $old_name ) . '%'
		)
	);
	if ( $wpdb->last_error ) {
		WP_CLI::error( 'Action Divider migration query failed: ' . $wpdb->last_error );
	}
	foreach ( $posts as $post ) {
		$last_id = (int) $post->ID;
		$blocks = parse_blocks( $post->post_content );
		$removed = 0;
		$count = $migrate_blocks( $blocks, $post->ID, 'revision' === $post->post_type, $removed );
		if ( null === $count ) {
			WP_CLI::warning( "Skipped revision {$post->ID} (parent {$post->post_parent}): Action Divider has no embedded ACF data; revision left unchanged." );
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
			WP_CLI::error( "Action Divider migration failed for post {$post->ID}: content changed concurrently or database update failed. " . $wpdb->last_error );
		}
		clean_post_cache( $post->ID );
		++$posts_changed;
		$blocks_changed += $count - $removed;
		$empty_blocks_removed += $removed;
	}
} while ( count( $posts ) === 100 );

WP_CLI::success( "Updated {$posts_changed} posts, revisions or reusable content items; migrated {$blocks_changed} Action Divider blocks." );
WP_CLI::log( "Removed {$empty_blocks_removed} empty Action Divider blocks." );
if ( $revisions_skipped ) {
	WP_CLI::warning( "Revisions skipped due to missing ACF data: {$revisions_skipped}. Restoring them may reintroduce the unsupported Action Divider block." );
}
PHP
