package dev.libreta.app;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/**
 * A stand-in for Lecturas' {@code FileProvider} (test APK only, see src/androidTest/AndroidManifest.xml):
 * {@code content://dev.libreta.app.test.lecturas/<name>.libreta} serves {@code archives/<name>.libreta} of the
 * conformance corpus read-only, with the display name and type a {@code FileProvider} reports.
 *
 * <p>Java on purpose: the provider runs in the test package's own process (another uid, as Lecturas would), where the
 * Kotlin standard library is not on the class path (the test APK leaves it to the app APK).
 */
public final class LecturasTestProvider extends ContentProvider {
    public static final String AUTHORITY = "dev.libreta.app.test.lecturas";
    public static final String MIME = "application/vnd.libreta+json";
    /** What Lecturas names the file it shares. */
    public static final String DISPLAY = "Notas — Física universitaria, vol. 2.libreta";

    public static Uri uri(String name) {
        return Uri.parse("content://" + AUTHORITY + "/" + name);
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    private static String asset(Uri uri) throws FileNotFoundException {
        String name = uri.getLastPathSegment();
        if (name == null || !name.matches("lecturas-[a-z]+\\.libreta")) throw new FileNotFoundException(String.valueOf(uri));
        return "archives/" + name;
    }

    @Override
    public String getType(Uri uri) {
        return MIME;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) throw new SecurityException("read only");
        Context context = getContext();
        if (context == null) throw new FileNotFoundException(String.valueOf(uri));
        File copy = new File(context.getCacheDir(), uri.getLastPathSegment());
        try (InputStream in = context.getAssets().open(asset(uri)); OutputStream out = new FileOutputStream(copy)) {
            byte[] buf = new byte[64 * 1024];
            for (int n; (n = in.read(buf)) > 0; ) out.write(buf, 0, n);
        } catch (IOException e) {
            throw new FileNotFoundException(e.getMessage());
        }
        return ParcelFileDescriptor.open(copy, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        long size = 0;
        try (InputStream in = getContext().getAssets().open(asset(uri))) {
            byte[] buf = new byte[64 * 1024];
            for (int n; (n = in.read(buf)) > 0; ) size += n;
        } catch (IOException e) {
            return null;
        }
        String[] columns = projection != null ? projection : new String[] {OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};
        Object[] row = new Object[columns.length];
        for (int i = 0; i < columns.length; i++) {
            if (OpenableColumns.SIZE.equals(columns[i])) row[i] = size;
            else if (OpenableColumns.DISPLAY_NAME.equals(columns[i])) row[i] = DISPLAY;
        }
        MatrixCursor cursor = new MatrixCursor(columns);
        cursor.addRow(row);
        return cursor;
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        return null;
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        return 0;
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        return 0;
    }
}
