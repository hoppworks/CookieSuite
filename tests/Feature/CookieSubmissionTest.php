<?php

namespace Tests\Feature;

use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\Mail;
use PHPUnit\Framework\Attributes\DataProvider;
use Tests\TestCase;

class CookieSubmissionTest extends TestCase
{
    use DatabaseTransactions;

    public function test_fractional_quantity_is_rejected_before_storage_or_mail(): void
    {
        Mail::fake();

        // The HTTP request exercises Laravel validation independently of the browser input.
        $this->from(route('cookies.create'))
            ->post(route('cookies.store'), $this->cookie('Fractional quantity test', '1.5'))
            ->assertRedirect(route('cookies.create'))
            ->assertSessionHasErrors('quantity');

        $this->get(route('cookies.index'))->assertOk()->assertDontSeeText('Fractional quantity test');
        Mail::assertNothingSent();
    }

    #[DataProvider('invalidRecipients')]
    public function test_missing_or_invalid_recipient_prevents_creation(?string $recipient): void
    {
        config(['app.admin_email' => $recipient]);
        $name = 'Invalid recipient test';

        $this->post(route('cookies.store'), $this->cookie($name, '42'))->assertServerError();
        $this->get(route('cookies.index'))->assertOk()->assertDontSeeText($name);
    }

    public static function invalidRecipients(): array
    {
        return [
            'missing' => [null],
            'malformed' => ['invalid recipient'],
            'multiple' => ['admin@example.test,other@example.test'],
        ];
    }

    private function cookie(string $name, string $quantity): array
    {
        return ['name' => $name, 'quantity' => $quantity, 'production_date' => '2026-12-14'];
    }
}
