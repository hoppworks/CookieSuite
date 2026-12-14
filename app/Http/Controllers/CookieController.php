<?php

namespace App\Http\Controllers;

use App\Mail\CookieCreated;
use App\Models\Cookie;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Facades\Mail;
use RuntimeException;
use Symfony\Component\Mailer\Exception\TransportExceptionInterface;

class CookieController extends Controller
{
    // Read the current production records for every visit to the list.
    public function index()
    {
        $cookies = Cookie::all();
        return view('cookies.index', compact('cookies'));
    }

    // Show form to create a new cookie
    public function create()
    {
        return view('cookies.create');
    }

    // Store a new cookie
    public function store(Request $request)
    {
        $request->validate([
            'name' => 'required',
            'quantity' => 'required|integer',
            'production_date' => 'required|date',
        ]);

        $recipient = config('app.admin_email');
        if (! is_string($recipient) || filter_var($recipient, FILTER_VALIDATE_EMAIL) === false) {
            throw new RuntimeException('ADMIN_MAIL must contain one valid email address.');
        }

        $cookie = Cookie::create($request->all());

        $redirect = redirect()->route('cookies.index')->with('success', 'Cookie created successfully.');

        try {
            Mail::to($recipient)->send(new CookieCreated($cookie));
        } catch (TransportExceptionInterface) {
            // The cookie is already saved. Retrying the request can create a duplicate.
            Log::warning('Cookie notification email could not be sent.', ['cookie_id' => $cookie->getKey()]);
            $redirect->with('warning', 'The notification email could not be sent.');
        }

        return $redirect;
    }

    // Show a single cookie
    public function show($id)
    {
        $cookie = Cookie::findOrFail($id);
        return view('cookies.show', compact('cookie'));
    }

    // Show form to edit a cookie
    public function edit($id)
    {
        $cookie = Cookie::findOrFail($id);
        return view('cookies.edit', compact('cookie'));
    }

    // Update a cookie
    public function update(Request $request, $id)
    {
        $request->validate([
            'name' => 'required',
            'quantity' => 'required|integer',
            'production_date' => 'required|date',
        ]);

        $cookie = Cookie::findOrFail($id);
        $cookie->update($request->all());
        return redirect()->route('cookies.index')->with('success', 'Cookie updated successfully.');
    }

    // Delete a cookie
    public function destroy($id)
    {
        $cookie = Cookie::findOrFail($id);
        $cookie->delete();
        return redirect()->route('cookies.index')->with('success', 'Cookie deleted successfully.');
    }
}
