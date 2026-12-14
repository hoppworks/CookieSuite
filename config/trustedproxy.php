<?php

return [
    // Match only the IP address of each actual proxy hop.
    'proxies' => array_values(array_filter(
        array_map('trim', explode(',', (string) env('TRUSTED_PROXIES', ''))),
        static fn (string $proxy): bool => filter_var($proxy, FILTER_VALIDATE_IP) !== false,
    )),
];
