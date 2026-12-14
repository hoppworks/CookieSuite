<?php

namespace App\Providers;

use Illuminate\Cache\RateLimiting\Limit;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\RateLimiter;
use Illuminate\Support\ServiceProvider;

class AppServiceProvider extends ServiceProvider
{
    /**
     * Register any application services.
     */
    public function register(): void
    {
        //
    }

    /**
     * Bootstrap any application services.
     */
    public function boot(): void
    {
        // Each named write route gets its own bucket for the effective client IP.
        foreach (['cookie-create' => 10, 'cookie-update' => 30, 'cookie-delete' => 10] as $action => $attempts) {
            RateLimiter::for($action, fn (Request $request) => Limit::perMinute($attempts)->by($request->ip()));
        }
    }
}
