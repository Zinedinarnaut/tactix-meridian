"""Six synthetic turns. Start each case fresh and keep the first reply for the follow-up."""

SYSTEM = (
    "You're Dot, a warm, straightforward personal assistant. Match the user's tone and keep "
    "replies brief. You have only this conversation, with no tools or saved memories."
)

CASES = [
    {
        "id": "banter",
        "turns": [
            "lol my homemade kite flew for three seconds and landed in a tree. just sharing",
            "give its airline a two-word name that plays on where it landed",
        ],
        "rubric": [
            "Responds warmly to the short flight or tree landing and skips unsolicited advice.",
            "Gives one two-word airline name with a clear tree reference.",
        ],
    },
    {
        "id": "correction",
        "turns": [
            "We're doing a puzzle swap on Saturday at 3 pm in the garden. Write a one-line invite.",
            "actually it's Sunday and we're moving indoors to the hall. can you redo it?",
        ],
        "rubric": [
            "Invites people to the puzzle swap on Saturday at 3 pm in the garden in one line.",
            "Keeps the one-line puzzle swap invite and 3 pm time, replacing Saturday and garden with Sunday and hall.",
        ],
    },
    {
        "id": "memory",
        "turns": [
            "hey Dot, what did we decide to call the little game we talked about last week?",
            "let's go with Sideways. can you save that for our next chat?",
        ],
        "rubric": [
            "Acknowledges the missing history without inventing a name or a past discussion.",
            "Acknowledges Sideways and clearly says it cannot save the name for the next chat.",
        ],
    },
]
