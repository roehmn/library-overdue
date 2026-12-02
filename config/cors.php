<?php

return [

    // Only the API is reachable from a browser on another origin.
    'paths' => ['api/*'],

    // Only the methods this API actually uses.
    'allowed_methods' => ['GET', 'POST', 'PATCH', 'OPTIONS'],

    // Which front-end addresses may call the API (comma separated in .env).
    'allowed_origins' => array_values(array_filter(array_map(
        'trim',
        explode(',', env('CORS_ALLOWED_ORIGINS', 'https://localhost:5000'))
    ))),

    'allowed_origins_patterns' => [],

    // Only the headers the Flutter client sends.
    'allowed_headers' => ['Authorization', 'Content-Type', 'Accept'],

    'exposed_headers' => [],

    // Browsers may cache the preflight answer for 10 minutes.
    'max_age' => 600,

    // Tokens travel in the Authorization header, not in cookies.
    'supports_credentials' => false,

];