/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * Adapts a progress bar to automatically display progress of a Gale.ProgressMonitor.
 */
public class MonitoredProgressBar : Gtk.ProgressBar {
    private Gale.ProgressMonitor? monitor = null;

    public void set_progress_monitor(Gale.ProgressMonitor monitor) {
        this.monitor = monitor;
        monitor.start.connect(on_start);
        monitor.finish.connect(on_finish);
        monitor.update.connect(on_update);

        fraction = monitor.progress;
    }

    private void on_start() {
        fraction = 0.0;
    }

    private void on_update(double total_progress, double change, Gale.ProgressMonitor monitor) {
        fraction = total_progress;
    }

    private void on_finish() {
        fraction = 1.0;
    }
}

