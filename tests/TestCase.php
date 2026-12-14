<?php

namespace Tests;

use Illuminate\Foundation\Application;
use Illuminate\Foundation\Testing\TestCase as BaseTestCase;
use LogicException;

abstract class TestCase extends BaseTestCase
{
    public function createApplication(): Application
    {
        $app = parent::createApplication();
        $config = $app->make('config');
        $database = $config->get('database.connections.pgsql');

        // Check the effective configuration before a feature test can open a transaction.
        if (! $app->environment('testing')
            || $config->get('database.default') !== 'pgsql'
            || $database['host'] !== 'db-phpunit'
            || $database['database'] !== 'cookiecraft_phpunit_test'
            || ! in_array($database['url'], [null, ''], true)) {
            throw new LogicException('PHPUnit requires the isolated PostgreSQL Compose test database.');
        }

        if ($config->get('mail.default') !== 'array' || $config->get('app.admin_email') !== 'admin@example.test') {
            throw new LogicException('PHPUnit requires the array mailer and the reserved test recipient.');
        }

        return $app;
    }
}
