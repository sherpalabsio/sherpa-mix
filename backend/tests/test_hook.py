from app.downloader import find_hook_end

TALK = [f"w{n}a w{n}b w{n}c w{n}d w{n}e w{n}f" for n in range(200)]  # every line different


def video(opening):
    """Opening lines, then the real talk one line every 5 seconds."""
    lines = [(i * 4.0, i * 4.0 + 4, text) for i, text in enumerate(opening)]
    start = len(opening) * 4.0
    return lines + [(start + i * 5.0, start + i * 5.0 + 5, text) for i, text in enumerate(TALK)]


def test_hook_of_clips_from_later_is_found():
    lines = video([TALK[150], TALK[90], "meet our guest today who builds things", TALK[120], TALK[60]])
    assert find_hook_end(lines) == 20.0


def test_video_without_hook_is_left_alone():
    assert find_hook_end(video(["hello and welcome to the show everyone", "today we talk about cars"])) == 0


def test_one_early_repeat_is_not_a_hook():
    assert find_hook_end(video([TALK[150], "hello and welcome to the show everyone"])) == 0
