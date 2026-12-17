/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Application.CommandTest : TestCase {


    private class TestCommand : EmailCommand {

        public string log = "";
        public bool should_fail = false;
        public bool is_undoable = true;

        public override bool can_undo {
            get { return this.is_undoable; }
        }

        public TestCommand(Geary.Folder location) {
            base(
                location,
                new Gee.LinkedList<Geary.App.Conversation>(),
                new Gee.LinkedList<Geary.EmailIdentifier>()
            );
        }

        public override async void execute(GLib.Cancellable? cancellable)
            throws GLib.Error {
            run("e");
        }

        public override async void undo(GLib.Cancellable? cancellable)
            throws GLib.Error {
            run("u");
        }

        public override async void redo(GLib.Cancellable? cancellable)
            throws GLib.Error {
            run("r");
        }

        private void run(string entry) throws GLib.Error {
            if (this.should_fail) {
                throw new GLib.IOError.FAILED("Failed");
            }
            this.log += entry;
        }

    }


    private Geary.Account? account_a = null;
    private Geary.Account? account_b = null;
    private Geary.Folder? folder_a = null;
    private Geary.Folder? folder_b = null;


    public CommandTest() {
        base("Application.CommandTest");
        add_test("last_undoable", last_undoable);
        add_test("last_redoable", last_redoable);
        add_test("grouped", grouped);
        add_test("grouped_failure", grouped_failure);
        add_test("grouped_partly_undoable", grouped_partly_undoable);
        add_test("grouped_account_removed", grouped_account_removed);
    }

    public override void set_up() {
        this.account_a = new_account("a");
        this.account_b = new_account("b");
        this.folder_a = new Mock.Folder(
            this.account_a, null, null, INBOX, null
        );
        this.folder_b = new Mock.Folder(
            this.account_b, null, null, INBOX, null
        );
    }

    public override void tear_down() {
        this.account_a = null;
        this.account_b = null;
        this.folder_a = null;
        this.folder_b = null;
    }

    public void last_undoable() throws GLib.Error {
        var a = new CommandStack();
        var b = new CommandStack();
        var stacks = new Gee.ArrayList<CommandStack>.wrap({ a, b });
        assert_null(CommandStack.get_last_undoable(stacks));

        execute(a, new TestCommand(this.folder_a));
        execute(b, new TestCommand(this.folder_b));
        execute(a, new TestCommand(this.folder_a));
        assert_true(CommandStack.get_last_undoable(stacks) == a);
        undo(a);
        assert_true(CommandStack.get_last_undoable(stacks) == b);
        undo(b);
        assert_true(CommandStack.get_last_undoable(stacks) == a);
        undo(a);
        assert_null(CommandStack.get_last_undoable(stacks));
    }

    public void last_redoable() throws GLib.Error {
        var a = new CommandStack();
        var b = new CommandStack();
        var stacks = new Gee.ArrayList<CommandStack>.wrap({ a, b });
        execute(a, new TestCommand(this.folder_a));
        execute(b, new TestCommand(this.folder_b));
        assert_null(CommandStack.get_last_redoable(stacks));
        undo(b);
        undo(a);
        assert_true(CommandStack.get_last_redoable(stacks) == a);
        redo(a);
        assert_true(CommandStack.get_last_redoable(stacks) == b);

        // Just like for a single stack
        execute(a, new TestCommand(this.folder_a));
        assert_null(CommandStack.get_last_redoable(stacks));
    }

    public void grouped() throws GLib.Error {
        var a = new TestCommand(this.folder_a);
        var b = new TestCommand(this.folder_b);
        var stack = new CommandStack();
        execute(stack, new_grouped(a, b));
        undo(stack);
        redo(stack);
        assert_equal(a.log, "eur");
        assert_equal(b.log, "eur");
        assert_true(stack.can_undo);
    }

    public void grouped_failure() throws GLib.Error {
        var a = new TestCommand(this.folder_a);
        var b = new TestCommand(this.folder_b);
        var stack = new CommandStack();
        var command = new_grouped(a, b);
        EmailCommand? failed = null;
        command.failed.connect((part) => { failed = part; });

        a.should_fail = true;
        execute(stack, command);
        assert_true(failed == a);
        assert_equal<int?>(command.commands.size, 1);

        // Only what was done gets undone
        a.should_fail = false;
        undo(stack);
        assert_equal(a.log, "");
        assert_equal(b.log, "eu");

        b.should_fail = true;
        try {
            redo(stack);
            assert_not_reached();
        } catch (GLib.IOError.FAILED err) {
            // All good
        }
    }

    public void grouped_partly_undoable() throws GLib.Error {
        var a = new TestCommand(this.folder_a);
        var b = new TestCommand(this.folder_b);
        b.is_undoable = false;
        var stack = new CommandStack();
        execute(stack, new_grouped(a, b));
        undo(stack);
        redo(stack);
        undo(stack);
        assert_equal(a.log, "euru");
        // Must not be done a second time
        assert_equal(b.log, "e");
    }

    public void grouped_account_removed() throws GLib.Error {
        var a = new TestCommand(this.folder_a);
        var b = new TestCommand(this.folder_b);
        var command = new_grouped(a, b);
        assert_true(command.is_for(this.account_a));
        assert_true(command.account_removed(this.account_a) == IGNORE);
        assert_false(command.is_for(this.account_a));
        assert_equal<int?>(command.commands.size, 1);
        assert_true(Geary.Collection.first(command.commands) == b);
        assert_true(command.account_removed(this.account_b) == REMOVE);
    }

    private Geary.Account new_account(string id) {
        return new Mock.Account(
            new Geary.AccountInformation(
                id,
                OTHER,
                new Mock.CredentialsMediator(),
                new Geary.RFC822.MailboxAddress(null, id + "@example.com")
            )
        );
    }

    private GroupedEmailCommand new_grouped(TestCommand a, TestCommand b) {
        var command = new GroupedEmailCommand();
        command.add(a, null);
        command.add(b, null);
        return command;
    }

    private void execute(CommandStack stack, Command command)
        throws GLib.Error {
        stack.execute.begin(command, null, this.async_completion);
        stack.execute.end(async_result());
    }

    private void undo(CommandStack stack) throws GLib.Error {
        stack.undo.begin(null, this.async_completion);
        stack.undo.end(async_result());
    }

    private void redo(CommandStack stack) throws GLib.Error {
        stack.redo.begin(null, this.async_completion);
        stack.redo.end(async_result());
    }

}
