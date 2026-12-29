<?php
if (isset($_SERVER['HTTP_X_FORWARDED_PROTO']) && 'https' == $_SERVER['HTTP_X_FORWARDED_PROTO']) {
    $_SERVER['HTTPS'] = 'on';
}

define('WP_CONTENT_DIR', '/var/www/wp-content');
define('WP_AUTO_UPDATE_CORE', false );

$table_prefix  = getenv('TABLE_PREFIX') ?: 'wp_';

$allowed_constants = [
    'DB_NAME',
    'DB_USER',
    'DB_PASSWORD',
    'DB_HOST',
    'DB_CHARSET',
    'DB_COLLATE',
    'FS_METHOD',
    'WP_DEBUG',
    'WP_DEBUG_DISPLAY',
    'WP_DEBUG_LOG',
    'DISABLE_WP_CRON',
    'WP_CACHE',
    'EMPTY_TRASH_DAYS',
    'WP_POST_REVISIONS',
    'WP_HOME',
    'WP_SITEURL',
    'WP_MEMORY_LIMIT',
    'WP_MAX_MEMORY_LIMIT',
    'FORCE_SSL_ADMIN',
    'DISALLOW_FILE_EDIT',
    'DISALLOW_FILE_MODS',
    'AUTH_KEY',
    'SECURE_AUTH_KEY',
    'LOGGED_IN_KEY',
    'NONCE_KEY',
    'AUTH_SALT',
    'SECURE_AUTH_SALT',
    'LOGGED_IN_SALT',
    'NONCE_SALT',
];

$boolean_constants = [
    'DISABLE_WP_CRON',
    'WP_CACHE',
    'WP_DEBUG',
    'WP_DEBUG_DISPLAY',
    'WP_DEBUG_LOG',
    'FORCE_SSL_ADMIN',
    'DISALLOW_FILE_EDIT',
    'DISALLOW_FILE_MODS',
];

$integer_constants = [
    'EMPTY_TRASH_DAYS',
    'WP_POST_REVISIONS',
];

foreach ($_ENV as $key => $value) {
    $capitalized = strtoupper($key);
    $is_allowed = in_array($capitalized, $allowed_constants, true) || str_starts_with($capitalized, 'WP_REDIS_');
    if ($is_allowed && !defined($capitalized)) {
        if (in_array($capitalized, $boolean_constants, true)) {
            $parsed = filter_var($value, FILTER_VALIDATE_BOOLEAN, FILTER_NULL_ON_FAILURE);
            define($capitalized, null === $parsed ? false : $parsed);
        } elseif (in_array($capitalized, $integer_constants, true) && is_numeric($value)) {
            define($capitalized, (int) $value);
        } else {
            define($capitalized, $value);
        }
    }
}

if (!defined('WP_CACHE')) {
    define('WP_CACHE', false);
}

if (!defined('ABSPATH')) {
    define('ABSPATH', dirname(__FILE__) . '/');
}

require_once(ABSPATH . 'wp-settings.php');
@ini_set('display_errors', 0);
