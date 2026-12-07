$(function () {
  var $panel = $('#entry-type-choice');
  if (!$panel.length) {
    return;
  }

  var $form = $panel.closest('form');
  var $hidden = $('#content-record-entry-type');
  var $details = $('#content-record-details');
  var $message = $('#entry-type-choice-message');
  var $makeupBtn = $panel.find('[data-entry-type="makeup"]');
  var $extraBtn = $panel.find('[data-entry-type="extra_activity"]');
  var $confirmExtra = $panel.find('[data-entry-type="confirm_extra"]');
  var $cancel = $panel.find('[data-entry-type="cancel"]');
  var $openExisting = $('#entry-type-open-existing');
  var request = null;
  var requestSerial = 0;
  var current = { existing_count: 0, makeup: false, blocked: false, existing_id: null };

  var present = function (value) {
    if (value == null || value === '') {
      return false;
    }
    if (Object.prototype.toString.call(value) === '[object Array]') {
      return value.length > 0;
    }
    return true;
  };

  var fieldValue = function (suffix) {
    var value = '';
    $form.find('[name$="' + suffix + '"]').each(function () {
      var currentValue = $(this).val();
      if (present(currentValue)) {
        value = currentValue;
      }
    });
    return value;
  };

  var dateBlocked = function () {
    var $alert = $('#record-date-empty-alert');
    return $alert.length && !$alert.hasClass('hidden');
  };

  var syncAttachments = function () {
    var $section = $('#content-record-attachments-section');
    if (!$section.length) {
      return;
    }

    var type = $hidden.val();
    var visible = type === 'makeup' || type === 'extra_activity';
    $section.toggle(visible);
    $section.find(':input').prop('disabled', !visible);
  };

  var setLocked = function (locked) {
    $details.toggleClass('is-locked', !!locked);
    $form.data('entry-type-locked', !!locked);
    syncAttachments();

    var $submit = $form.find('input[type=submit], button[type=submit]');
    if (locked || dateBlocked()) {
      $submit.prop('disabled', true).addClass('disabled');
    } else {
      $submit.prop('disabled', false).removeClass('disabled');
    }
  };

  var resetButtons = function () {
    $panel.find('.entry-type-choice-btn').removeClass('btn-primary active').addClass('btn-default').hide();
    $cancel.hide();
  };

  var extraActivityAllowed = function () {
    return current.extra_activity === true || current.extra_activity === 'true';
  };

  var showChoiceButtons = function () {
    if (current.makeup) {
      $makeupBtn.show();
      if (extraActivityAllowed()) {
        $extraBtn.show();
      } else {
        $cancel.show();
      }
      return;
    }

    if (extraActivityAllowed()) {
      $confirmExtra.show();
      $cancel.show();
    }
  };

  var markSelected = function (type) {
    resetButtons();
    showChoiceButtons();
    var $button = type === 'extra_activity' && !current.makeup ? $confirmExtra : $panel.find('[data-entry-type="' + type + '"]');
    $button.removeClass('btn-default').addClass('btn-primary active').show();
  };

  var hidePanel = function () {
    $panel.hide();
    resetButtons();
    $openExisting.hide();
  };

  var editUrlFor = function (recordId) {
    var template = $form.attr('data-edit-url-template') || '';
    var url = template ? String(template).replace('__ID__', recordId) : '#';
    var modal = String($form.attr('data-modal')) === 'true';
    if (modal && url !== '#') {
      url += (url.indexOf('?') >= 0 ? '&' : '?') + 'modal=true';
    }
    return url;
  };

  var showPrompt = function (payload) {
    current = payload || {};
    var count = current.existing_count || 0;

    if (count < 1) {
      hidePanel();
      $hidden.val('');
      setLocked(false);
      return;
    }

    $panel.show();
    if (current.existing_id) {
      $openExisting.attr('href', editUrlFor(current.existing_id)).show();
    } else {
      $openExisting.hide();
    }

    if (current.blocked || count >= 2) {
      $message.text($panel.attr('data-blocked-message'));
      resetButtons();
      $cancel.show();
      $hidden.val('');
      setLocked(true);
      return;
    }

    if (!current.makeup && !extraActivityAllowed()) {
      $message.text($panel.attr('data-already-exists-message'));
      resetButtons();
      $cancel.show();
      $hidden.val('');
      setLocked(true);
      return;
    }

    if (current.makeup) {
      $message.text($panel.attr('data-with-makeup-message'));
      resetButtons();
      showChoiceButtons();
    } else {
      $message.text($panel.attr('data-without-makeup-message'));
      resetButtons();
      showChoiceButtons();
    }

    var selected = $hidden.val();
    if ((selected === 'makeup' && !current.makeup) || (selected === 'extra_activity' && !extraActivityAllowed())) {
      $hidden.val('');
      setLocked(true);
      return;
    }

    if (selected === 'makeup' || selected === 'extra_activity') {
      markSelected(selected);
      setLocked(false);
      return;
    }

    setLocked(true);
  };

  var refresh = function () {
    var date = fieldValue('[record_date]');
    var classroomId = fieldValue('[classroom_id]');
    if (!present(date) || !present(classroomId)) {
      hidePanel();
      setLocked(false);
      return;
    }

    var data = {
      classroom_id: classroomId,
      record_date: date,
      student_id: fieldValue('[student_id]')
    };

    if ($panel.attr('data-kind') === 'discipline') {
      var disciplineId = fieldValue('[discipline_id]');
      if (!present(disciplineId)) {
        hidePanel();
        setLocked(false);
        return;
      }
      data.discipline_id = disciplineId;
    } else {
      var areas = fieldValue('[knowledge_area_ids]');
      if (!present(areas)) {
        hidePanel();
        setLocked(false);
        return;
      }
      data.knowledge_area_ids = Object.prototype.toString.call(areas) === '[object Array]' ? areas.join(',') : areas;
    }

    if (request) {
      request.abort();
    }

    var serial = ++requestSerial;
    request = $.getJSON($panel.attr('data-status-url'), data).done(function (payload) {
      if (serial !== requestSerial) {
        return;
      }
      showPrompt(payload);
    }).fail(function (xhr) {
      if (xhr.statusText === 'abort' || serial !== requestSerial) {
        return;
      }
      hidePanel();
      setLocked(false);
    });
  };

  $makeupBtn.on('click', function () {
    $hidden.val('makeup');
    markSelected('makeup');
    setLocked(false);
  });

  $extraBtn.on('click', function () {
    $hidden.val('extra_activity');
    markSelected('extra_activity');
    setLocked(false);
  });

  $confirmExtra.on('click', function () {
    $hidden.val('extra_activity');
    markSelected('extra_activity');
    setLocked(false);
  });

  $cancel.on('click', function () {
    $hidden.val('');
    var $date = $form.find('[name$="[record_date]"]');
    if ($date.attr('type') === 'hidden') {
      var href = $openExisting.attr('href');
      if (href && href !== '#') {
        window.location.href = href;
      }
      return;
    }
    $date.val('').trigger('change');
    hidePanel();
    setLocked(false);
  });

  $form.on('submit', function (event) {
    if ($form.data('entry-type-locked')) {
      event.preventDefault();
      event.stopImmediatePropagation();
      return false;
    }
  });

  var timer;
  $form.on('change changeDate', '[name$="[record_date]"], [name$="[discipline_id]"], [name$="[knowledge_area_ids]"], [name$="[student_id]"]', function () {
    clearTimeout(timer);
    timer = setTimeout(refresh, 200);
  });

  window.ContentRecordEntryType = { refresh: refresh };
  syncAttachments();
  refresh();
});
