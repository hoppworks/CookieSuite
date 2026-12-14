<?php

namespace Tests\Feature;

use App\Models\Cookie;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\Mail;
use Tests\TestCase;

class CookieWriteLimitsTest extends TestCase
{
    use DatabaseTransactions;

    private const FIRST_CLIENT = '198.51.100.10';
    private const SECOND_CLIENT = '198.51.100.11';

    public function test_create_limit_is_per_client_and_expires(): void
    {
        Mail::fake();
        $this->freezeTime();
        $this->withServerVariables(['REMOTE_ADDR' => self::FIRST_CLIENT]);
        $store = route('cookies.store');
        $existing = Cookie::create($this->cookie('Can still edit'));

        for ($attempt = 1; $attempt <= 10; $attempt++) {
            $this->post($store, $this->cookie("Create limit $attempt"))->assertRedirect(route('cookies.index'));
        }

        $this->post($store, $this->cookie('Blocked creation'))->assertTooManyRequests();
        $this->get(route('cookies.index'))->assertOk()
            ->assertSeeText('Create limit 10')->assertDontSeeText('Blocked creation');
        Mail::assertSentCount(10);

        // The edit form uses POST with a method override and a separate limit.
        $this->post(route('cookies.update', $existing), ['_method' => 'PUT', ...$this->cookie('Edited while limited')])
            ->assertRedirect(route('cookies.index'));

        $this->withServerVariables(['REMOTE_ADDR' => self::SECOND_CLIENT])
            ->post($store, $this->cookie('Other client can create'))->assertRedirect(route('cookies.index'));

        $this->travel(61)->seconds();
        $this->withServerVariables(['REMOTE_ADDR' => self::FIRST_CLIENT])
            ->post($store, $this->cookie('Creation window reopened'))->assertRedirect(route('cookies.index'));
        $this->get(route('cookies.index'))->assertSeeText('Creation window reopened');
        Mail::assertSentCount(12);
    }

    public function test_update_limit_keeps_the_last_value_and_expires(): void
    {
        Mail::fake();
        $this->freezeTime();
        $this->withServerVariables(['REMOTE_ADDR' => self::FIRST_CLIENT]);
        $cookie = Cookie::create($this->cookie('Update limit'));
        $update = route('cookies.update', $cookie);
        $details = route('cookies.show', $cookie);

        for ($quantity = 1; $quantity <= 30; $quantity++) {
            $this->post($update, ['_method' => 'PUT', ...$this->cookie('Update limit', $quantity)])
                ->assertRedirect(route('cookies.index'));
        }

        $data = ['_method' => 'PUT', ...$this->cookie('Update limit', 99)];
        $this->post($update, $data)->assertTooManyRequests();
        $this->get($details)->assertOk()->assertSeeTextInOrder(['Quantity:', '30', 'Production Date:']);
        Mail::assertNothingSent();

        $deletable = Cookie::create($this->cookie('Can still delete'));
        $this->post(route('cookies.destroy', $deletable), ['_method' => 'DELETE'])->assertRedirect(route('cookies.index'));
        $this->withServerVariables(['REMOTE_ADDR' => self::SECOND_CLIENT])
            ->post($update, $data)->assertRedirect(route('cookies.index'));

        $this->travel(61)->seconds();
        $this->withServerVariables(['REMOTE_ADDR' => self::FIRST_CLIENT])
            ->post($update, ['_method' => 'PUT', ...$this->cookie('Update limit', 100)])
            ->assertRedirect(route('cookies.index'));
        $this->get($details)->assertOk()->assertSeeTextInOrder(['Quantity:', '100', 'Production Date:']);
        Mail::assertNothingSent();
    }

    public function test_delete_limit_keeps_the_blocked_cookie_and_expires(): void
    {
        Mail::fake();
        $this->freezeTime();
        $this->withServerVariables(['REMOTE_ADDR' => self::FIRST_CLIENT]);

        for ($attempt = 1; $attempt <= 10; $attempt++) {
            $cookie = Cookie::create($this->cookie("Delete limit $attempt"));
            $this->post(route('cookies.destroy', $cookie), ['_method' => 'DELETE'])->assertRedirect(route('cookies.index'));
        }

        $this->get(route('cookies.show', $cookie))->assertNotFound();
        $blocked = Cookie::create($this->cookie('Blocked deletion'));
        $details = route('cookies.show', $blocked);
        $this->post(route('cookies.destroy', $blocked), ['_method' => 'DELETE'])->assertTooManyRequests();
        $this->get($details)->assertOk()->assertSeeText('Blocked deletion');
        Mail::assertNothingSent();

        $this->post(route('cookies.store'), $this->cookie('Can still create'))->assertRedirect(route('cookies.index'));
        $other = Cookie::create($this->cookie('Other client can delete'));
        $this->withServerVariables(['REMOTE_ADDR' => self::SECOND_CLIENT])
            ->post(route('cookies.destroy', $other), ['_method' => 'DELETE'])->assertRedirect(route('cookies.index'));

        $this->travel(61)->seconds();
        $this->withServerVariables(['REMOTE_ADDR' => self::FIRST_CLIENT])
            ->post(route('cookies.destroy', $blocked), ['_method' => 'DELETE'])->assertRedirect(route('cookies.index'));
        $this->get($details)->assertNotFound();
        Mail::assertSentCount(1);
    }

    public function test_only_the_trusted_proxy_can_supply_the_client_ip_and_https_scheme(): void
    {
        Mail::fake();
        $proxy = '192.0.2.10';
        config(['trustedproxy.proxies' => [$proxy]]);
        $this->withServerVariables(['REMOTE_ADDR' => $proxy]);
        $first = ['X-Forwarded-For' => self::FIRST_CLIENT, 'X-Forwarded-Proto' => 'https'];
        $second = ['X-Forwarded-For' => self::SECOND_CLIENT, 'X-Forwarded-Proto' => 'https'];
        $base = 'http://cookies.example.test';
        $store = "$base/cookies";

        $this->get("$base/cookies/create", $first)
            ->assertOk()->assertSee('action="https://cookies.example.test/cookies"', false);
        for ($attempt = 1; $attempt <= 10; $attempt++) {
            $this->post($store, $this->cookie("Proxy limit $attempt"), $first)->assertRedirect('https://cookies.example.test');
        }
        $this->post($store, $this->cookie('Proxy blocked'), $first)->assertTooManyRequests();
        $this->post($store, $this->cookie('Second proxied client'), $second)->assertRedirect();

        // A direct peer cannot change its own bucket by submitting forwarding headers.
        $this->withServerVariables(['REMOTE_ADDR' => self::FIRST_CLIENT]);
        $this->get("$base/cookies/create", $second)
            ->assertOk()->assertSee('action="http://cookies.example.test/cookies"', false);
        $this->post($store, $this->cookie('Untrusted forwarding'), $second)->assertTooManyRequests();
        $this->get($base)->assertDontSeeText('Proxy blocked')->assertDontSeeText('Untrusted forwarding');
        Mail::assertSentCount(11);
    }

    private function cookie(string $name, int $quantity = 42): array
    {
        return ['name' => $name, 'quantity' => $quantity, 'production_date' => '2026-12-14'];
    }
}
