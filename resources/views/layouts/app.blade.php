<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>CookieSuite</title>
    {{-- Use the stylesheet from the same locked build that ships in the image. --}}
    @vite('resources/css/app.css')
</head>
<body>
    <div class="container">
        <h1 class="my-4">CookieSuite</h1>

        @if (session('success'))
            <div class="alert alert-success">
                {{ session('success') }}
            </div>
        @endif

        @if (session('warning'))
            <div class="alert" role="alert">
                {{ session('warning') }}
            </div>
        @endif

        @yield('content')
    </div>
</body>
</html>
