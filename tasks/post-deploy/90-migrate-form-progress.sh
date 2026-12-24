#!/bin/sh
set -eu

wp eval-file - <<'PHP'
<?php
global $wpdb;

$bar_name = 'acf/p4-gpch-block-form-progress-bar';
$text_name = 'acf/p4-gpch-block-form-counter-text';
$new_name = 'planet4-child-theme-switzerland/form-progress';

if ( ! WP_Block_Type_Registry::get_instance()->is_registered( $new_name ) ) {
	WP_CLI::error( 'The theme Form Progress block is not registered; refusing to migrate content.' );
}

$read_data = function ( $block, $post_id, $is_revision ) {
	$attrs = $block['attrs'] ?? [];
	if ( ! isset( $attrs['data'] ) || ! is_array( $attrs['data'] ) ) {
		if ( $is_revision ) {
			return null;
		}
		WP_CLI::error( "Form Progress block in post {$post_id} has no embedded ACF data; migration stopped." );
	}
	if ( ! empty( $block['innerBlocks'] ) || '' !== ( $block['innerHTML'] ?? '' ) ) {
		WP_CLI::error( "Form Progress block in post {$post_id} has saved inner content; migration stopped." );
	}
	$data = $attrs['data'];
	$read = function ( $key, $default ) use ( $data, $post_id ) {
		$value = $data[ $key ] ?? $default;
		if ( ! is_scalar( $value ) ) {
			WP_CLI::error( "Invalid Form Progress field {$key} in post {$post_id}; migration stopped." );
		}
		return $value;
	};
	$boolean = function ( $key, $default ) use ( $read, $post_id ) {
		$value = $read( $key, $default );
		if ( ! in_array( $value, [ true, false, 1, 0, '1', '0', '' ], true ) ) {
			WP_CLI::error( "Invalid Form Progress field {$key} in post {$post_id}; migration stopped." );
		}
		return (bool) $value;
	};
	$number = function ( $key, $default ) use ( $read, $post_id ) {
		$value = $read( $key, $default );
		if ( '' === $value ) {
			return (float) $default;
		}
		if ( ! is_numeric( $value ) || ! is_finite( (float) $value ) ) {
			WP_CLI::error( "Invalid Form Progress field {$key} in post {$post_id}; migration stopped." );
		}
		return (float) $value;
	};
	return [
		'goal'             => $number( 'goal', 1000 ),
		'additionalNumber' => $number( 'add_number', 0 ),
		'useFormCounter'   => $boolean( 'use_form_entry_counter', true ),
		'formIds'          => (string) $read( 'form_ids', '' ),
		'useGlobalCounter' => $boolean( 'use_global_counter', false ),
		'globalCounterUrl' => (string) $read( 'global_counter_url', '' ),
		'globalCounterKey' => (string) $read( 'global_counter_json_key', 'unique_count' ),
		'before'           => (string) $read( 'text_before', '' ),
		'after'            => (string) $read( 'text_after', '' ),
	];
};

$make_block = function ( &$block, $settings, $text_settings, $text_only ) use ( $new_name ) {
	$attrs = $block['attrs'] ?? [];
	unset( $attrs['id'], $attrs['name'], $attrs['data'], $attrs['mode'] );
	if ( isset( $attrs['className'] ) && ! is_string( $attrs['className'] ) ) {
		WP_CLI::error( 'Invalid Form Progress block className; migration stopped.' );
	}
	$classes = preg_split( '/\s+/', trim( $attrs['className'] ?? '' ), -1, PREG_SPLIT_NO_EMPTY );
	$classes = array_values( array_diff( $classes, [ 'is-style-progress-bar', 'is-style-text-only' ] ) );
	if ( $text_only ) {
		$classes[] = 'is-style-text-only';
	}
	if ( $classes ) {
		$attrs['className'] = implode( ' ', $classes );
	} else {
		unset( $attrs['className'] );
	}
	$text = '%completed% / %target%';
	if ( null !== $text_settings ) {
		$text = str_replace( '%', '%%', $text_settings['before'] ) . ' %completed% ' . str_replace( '%', '%%', $text_settings['after'] );
	}
	unset( $settings['before'], $settings['after'] );
	$block['blockName'] = $new_name;
	$block['attrs'] = array_merge( $attrs, $settings, [ 'text' => $text ] );
	$block['innerHTML'] = '';
	$block['innerContent'] = [];
};

$migrate_blocks = function ( &$blocks, $parent_content, $post_id, $is_revision, &$stats ) use ( &$migrate_blocks, $bar_name, $text_name, $read_data, $make_block ) {
	$positions = [];
	if ( null !== $parent_content ) {
		foreach ( $parent_content as $position => $part ) {
			if ( null === $part ) {
				$positions[] = $position;
			}
		}
		if ( count( $positions ) !== count( $blocks ) ) {
			WP_CLI::error( "Unexpected nested block structure in post {$post_id}; migration stopped." );
		}
	}
	$data = [];
	$removed = [];
	foreach ( $blocks as $index => &$block ) {
		if ( in_array( $block['blockName'], [ $bar_name, $text_name ], true ) ) {
			if ( [] === ( $block['attrs'] ?? [] ) && '' === ( $block['innerHTML'] ?? '' ) && empty( $block['innerBlocks'] ) ) {
				$block['blockName'] = null;
				$block['innerContent'] = [];
				$removed[ $index ] = true;
				++$stats['empty'];
				continue;
			}
			$data[ $index ] = $read_data( $block, $post_id, $is_revision );
			if ( null === $data[ $index ] ) {
				return false;
			}
		} elseif ( ! empty( $block['innerBlocks'] ) && ! $migrate_blocks( $block['innerBlocks'], $block['innerContent'], $post_id, $is_revision, $stats ) ) {
			return false;
		}
	}
	unset( $block );
	$used = [];
	foreach ( $data as $index => $settings ) {
		if ( isset( $used[ $index ] ) ) {
			continue;
		}
		$next = $index + 1;
		while ( isset( $blocks[ $next ] ) && ! isset( $removed[ $next ] ) && null === $blocks[ $next ]['blockName'] && '' === trim( $blocks[ $next ]['innerHTML'] ?? '' ) ) {
			++$next;
		}
		$adjacent = isset( $data[ $next ] ) && ! isset( $used[ $next ] ) && $blocks[ $index ]['blockName'] !== $blocks[ $next ]['blockName'];
		if ( $adjacent && null !== $parent_content ) {
			$between = array_slice( $parent_content, $positions[ $index ] + 1, $positions[ $next ] - $positions[ $index ] - 1 );
			foreach ( $between as $part ) {
				if ( null !== $part && '' !== trim( $part ) ) {
					$adjacent = false;
					break;
				}
			}
		}
		if ( $adjacent ) {
			$bar_index = $bar_name === $blocks[ $index ]['blockName'] ? $index : $next;
			$text_index = $bar_index === $index ? $next : $index;
			$bar_settings = $data[ $bar_index ];
			$text_settings = $data[ $text_index ];
			$text_attrs = array_diff_key( $blocks[ $text_index ]['attrs'], array_flip( [ 'id', 'name', 'data', 'mode' ] ) );
			if ( $text_attrs ) {
				WP_CLI::warning( "Form Progress pair in post {$post_id}: text block attributes " . implode( ', ', array_keys( $text_attrs ) ) . ' are not retained; the bar attributes are used.' );
			}
			$comparison_keys = [ 'additionalNumber', 'useFormCounter', 'formIds', 'useGlobalCounter', 'globalCounterUrl', 'globalCounterKey' ];
			foreach ( $comparison_keys as $key ) {
				if ( $bar_settings[ $key ] !== $text_settings[ $key ] ) {
					WP_CLI::warning( "Form Progress pair in post {$post_id} has differing counter settings; using the bar settings." );
					++$stats['mismatches'];
					break;
				}
			}
			$make_block( $blocks[ $bar_index ], $bar_settings, $text_settings, false );
			$blocks[ $text_index ]['blockName'] = null;
			$blocks[ $text_index ]['attrs'] = [];
			$blocks[ $text_index ]['innerContent'] = [];
			$used[ $index ] = $used[ $next ] = true;
			++$stats['pairs'];
		} else {
			$text_only = $text_name === $blocks[ $index ]['blockName'];
			$make_block( $blocks[ $index ], $settings, $text_only ? $settings : null, $text_only );
			$used[ $index ] = true;
			++$stats['single'];
		}
	}
	return true;
};

$last_id = 0;
$posts_changed = 0;
$revisions_skipped = 0;
$totals = [ 'pairs' => 0, 'single' => 0, 'empty' => 0, 'mismatches' => 0 ];
do {
	$posts = $wpdb->get_results( $wpdb->prepare(
		"SELECT ID, post_type, post_parent, post_content FROM {$wpdb->posts} WHERE ID > %d AND (post_content LIKE %s OR post_content LIKE %s) ORDER BY ID LIMIT 100",
		$last_id,
		'%' . $wpdb->esc_like( $bar_name ) . '%',
		'%' . $wpdb->esc_like( $text_name ) . '%'
	) );
	if ( $wpdb->last_error ) {
		WP_CLI::error( 'Form Progress migration query failed: ' . $wpdb->last_error );
	}
	foreach ( $posts as $post ) {
		$last_id = (int) $post->ID;
		$blocks = parse_blocks( $post->post_content );
		$stats = [ 'pairs' => 0, 'single' => 0, 'empty' => 0, 'mismatches' => 0 ];
		if ( ! $migrate_blocks( $blocks, null, $post->ID, 'revision' === $post->post_type, $stats ) ) {
			WP_CLI::warning( "Skipped revision {$post->ID} (parent {$post->post_parent}): Form Progress block has no embedded ACF data; revision left unchanged." );
			++$revisions_skipped;
			continue;
		}
		if ( ! $stats['pairs'] && ! $stats['single'] && ! $stats['empty'] ) {
			continue;
		}
		$content = serialize_blocks( $blocks );
		$updated = $wpdb->query( $wpdb->prepare(
			"UPDATE {$wpdb->posts} SET post_content = %s WHERE ID = %d AND BINARY post_content = BINARY %s",
			$content,
			$post->ID,
			$post->post_content
		) );
		if ( 1 !== $updated ) {
			WP_CLI::error( "Form Progress migration failed for post {$post->ID}: content changed concurrently or database update failed. " . $wpdb->last_error );
		}
		clean_post_cache( $post->ID );
		++$posts_changed;
		foreach ( $totals as $key => $unused ) {
			$totals[ $key ] += $stats[ $key ];
		}
	}
} while ( count( $posts ) === 100 );

WP_CLI::success( "Updated {$posts_changed} posts, revisions or reusable content items; merged {$totals['pairs']} pairs and migrated {$totals['single']} individual Form Progress blocks." );
WP_CLI::log( "Removed {$totals['empty']} empty blocks; {$totals['mismatches']} pairs had differing settings." );
if ( $revisions_skipped ) {
	WP_CLI::warning( "Revisions skipped due to missing ACF data: {$revisions_skipped}. Restoring them may reintroduce unsupported blocks." );
}
PHP