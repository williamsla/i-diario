$(function () {
  'use strict';

  var $formElement = $('#discipline-content-record-form');
  var unsavedGuard = null;
  if ($formElement.length && typeof UnsavedChangesGuard !== 'undefined') {
    unsavedGuard = UnsavedChangesGuard.watch($formElement, {
      title: 'Deseja salvar este registro antes de sair?',
      message: 'Você fez alterações no registro de conteúdo que ainda não foram salvas. ' +
               'Se sair agora, suas alterações serão perdidas.'
    });
  }

  var markContentFormChanged = function () {
    if (unsavedGuard) {
      unsavedGuard.markAsChanged();
    }
  };

  var runWithoutUnsavedTracking = function (fn) {
    if (unsavedGuard && unsavedGuard.withoutTracking) {
      unsavedGuard.withoutTracking(fn);
      return;
    }

    fn();
  };

  // A abertura do registro novo recarrega disciplina e quantidade de aulas.
  // Isso não é edição: se o usuário ainda não mexeu, a base volta ao estado atual.
  var refreshBaselineIfUntouched = function () {
    if (!unsavedGuard || unsavedGuard.hasUserEdits()) {
      return;
    }

    unsavedGuard.reset();
  };

  $('.list-group.checked-list-box .list-group-item:not(.initialized)').each(initializeListEvents);

  // Regular expression for dd/mm/yyyy date including validation for leap year and more
  var dateRegex = '^(?:(?:31(\\/)(?:0?[13578]|1[02]))\\1|(?:(?:29|30)(\\/)(?:0?[1,3-9]|1[0-2])\\2))(?:(?:1[6-9]|[2-9]\\d)?\\d{2})$|^(?:29(\\/)0?2\\3(?:(?:(?:1[6-9]|[2-9]\\d)?(?:0[48]|[2468][048]|[13579][26])|(?:(?:16|[2468][048]|[3579][26])00))))$|^(?:0?[1-9]|1\\d|2[0-8])(\\/)(?:(?:0?[1-9])|(?:1[0-2]))\\4(?:(?:1[6-9]|[2-9]\\d)?\\d{2})$';
  var isoDateRegex = /^\d{4}-\d{2}-\d{2}$/;
  var flashMessages = new FlashMessages();
  var $form = $('#discipline-content-record-form');
  var isModalForm = $form.data('modal') === true || $form.data('modal') === 'true' || $form.attr('data-modal') === 'true';
  if (isModalForm && typeof UnsavedChangesGuard !== 'undefined') {
    UnsavedChangesGuard.listenForModalClose(unsavedGuard);
  }
  var apiPaths = {
    disciplinesForRecordDate: $form.attr('data-disciplines-for-record-date-url') || $form.data('disciplinesForRecordDateUrl'),
    findExisting: $form.attr('data-find-existing-url') || $form.data('findExistingUrl'),
    newUrl: $form.attr('data-new-url') || $form.data('newUrl'),
    editUrlTemplate: $form.attr('data-edit-url-template') || $form.data('editUrlTemplate')
  };
  var $recordDateEmptyAlert = $('#record-date-empty-alert');
  var $recordDateEmptyMessage = $('#record-date-empty-message');
  var $recordDateHint = $('#record-date-hint');
  var $classroom = $('#discipline_content_record_content_record_attributes_classroom_id');
  var $discipline = $('#discipline_content_record_discipline_id');
  var $recordDate = $('#discipline_content_record_content_record_attributes_record_date');
  var $student = $('#discipline_content_record_content_record_attributes_student_id');
  var $class_number = $('#discipline_content_record_class_number');
  var idContentsCounter = 1;
  var isDisciplineReadonly = $discipline.prop('readonly');
  // Registro novo: limpa a lista inteira ao trocar data/disciplina.
  // Edição: preserva .manual (salvos/usuário) e só substitui itens vindos do plano via AJAX.
  var isPersistedRecord = !!$('#discipline_content_record_content_record_attributes_id').val();
  var lastDisciplineId = '';
  var currentRecordId = $form.attr('data-record-id') || $form.data('recordId') || null;
  var lastStudentId = String(getStudentValue());
  var redirectingToExisting = false;

  function getStudentValue() {
    if (!$student.length) {
      return '';
    }

    try {
      if ($student.data('select2')) {
        return $student.select2('val') || '';
      }
    } catch (e) {}

    return $student.val() || '';
  }

  var isValidRecordDate = function (date) {
    return !_.isEmpty(date) && (!_.isEmpty(String(date).match(dateRegex)) || isoDateRegex.test(date));
  };

  var appendModalParam = function (url) {
    if (!isModalForm || _.isEmpty(url)) {
      return url;
    }

    return url + (url.indexOf('?') >= 0 ? '&' : '?') + 'modal=true';
  };

  var redirectToEdit = function (recordId) {
    if (!recordId || String(recordId) === String(currentRecordId)) {
      loadContents();
      return;
    }

    var editUrl = apiPaths.editUrlTemplate
      ? String(apiPaths.editUrlTemplate).replace('__ID__', recordId)
      : '/registros-de-conteudos-por-disciplina/' + recordId + '/editar';

    redirectingToExisting = true;
    window.location.href = appendModalParam(editUrl);
  };

  var redirectToNew = function (studentId) {
    var classroom_id = getInputValue($classroom);
    var discipline_id = getInputValue($discipline);
    var date = getInputValue($recordDate);
    var class_number = getInputValue($class_number);
    var params = [];

    if (!_.isEmpty(classroom_id)) {
      params.push('classroom_id=' + encodeURIComponent(classroom_id));
    }
    if (!_.isEmpty(discipline_id)) {
      params.push('discipline_id=' + encodeURIComponent(discipline_id));
    }
    if (!_.isEmpty(date)) {
      params.push('recorded_at=' + encodeURIComponent(date));
    }
    if (!_.isEmpty(studentId)) {
      params.push('student_id=' + encodeURIComponent(studentId));
    }
    if (!_.isEmpty(class_number)) {
      params.push('class_number=' + encodeURIComponent(class_number));
    }
    if (isModalForm) {
      params.push('modal=true');
    }

    var newUrl = apiPaths.newUrl || '/registros-de-conteudos-por-disciplina/novo';
    redirectingToExisting = true;
    window.location.href = newUrl + (params.length ? '?' + params.join('&') : '');
  };

  var loadExistingRecordForStudent = function (studentId) {
    if (redirectingToExisting || _.isEmpty(apiPaths.findExisting)) {
      loadContents();
      return;
    }

    var classroom_id = getInputValue($classroom);
    var discipline_id = getInputValue($discipline);
    var date = getInputValue($recordDate);
    var class_number = getInputValue($class_number);
    studentId = studentId == null ? getStudentValue() : studentId;

    if (_.isEmpty(classroom_id) || _.isEmpty(discipline_id) || !isValidRecordDate(date)) {
      loadContents();
      return;
    }

    var requestData = {
      classroom_id: classroom_id,
      discipline_id: discipline_id,
      record_date: date,
      student_id: studentId
    };

    // Só filtra por class_number quando houver valor — evita perder registro salvo com outro/sem número
    if (!_.isEmpty(class_number)) {
      requestData.class_number = class_number;
    }

    $.ajax({
      url: apiPaths.findExisting,
      dataType: 'json',
      data: requestData
    }).done(function (payload) {
      var existingId = payload && payload.id;

      if (existingId) {
        if (!isPersistedRecord && $('#entry-type-choice').length) {
          loadContents();
          if (window.ContentRecordEntryType) {
            window.ContentRecordEntryType.refresh();
          }
          return;
        }

        redirectToEdit(existingId);
        return;
      }

      if (isPersistedRecord) {
        redirectToNew(studentId);
        return;
      }

      loadContents();
    }).fail(function () {
      loadContents();
    });
  };

  var keepLoadedListItem = function ($item) {
    return $item.hasClass('manual') ||
      $item.hasClass('saved') ||
      $item.find('input[type=checkbox]').prop('checked');
  };

  var removeReloadedListItems = function (selector) {
    $(selector).children('.list-group-item').each(function () {
      var $item = $(this);
      if (!keepLoadedListItem($item)) {
        $item.remove();
      }
    });
  };

  var clearContentsAndObjectivesLists = function () {
    if (isPersistedRecord) {
      removeReloadedListItems('#contents-list');
      removeReloadedListItems('#objectives-list');
    } else {
      $('#contents-list .list-group-item').remove();
      $('#objectives-list .list-group-item').remove();
    }
  };

  var getInputValue = function ($input) {
    if (!$input || !$input.length) {
      return '';
    }

    try {
      if ($input.data('select2')) {
        return $input.select2('val');
      }
    } catch (e) {}

    return $input.val();
  };

  lastDisciplineId = String(getInputValue($discipline) || '');

  $classroom.on('change', function () {
    var classroom_id = getInputValue($classroom);

    $discipline.select2('val', '');
    $discipline.select2({ data: [] });

    if (!_.isEmpty(classroom_id)) {
      reloadDisciplinesForSelectedDate({ reloadContents: true });
    }
  });

  var syncSubmitButtonState = function () {
    if ($form.data('entry-type-locked')) {
      $form.find('input[type=submit]').prop('disabled', true).addClass('disabled');
      return;
    }

    if (isModalForm) {
      $form.find('input[type=submit]').prop('disabled', false).removeClass('disabled');
      return;
    }

    if (!$recordDateEmptyAlert.hasClass('hidden')) {
      $form.find('input[type=submit]').addClass('disabled');
      return;
    }

    $form.find('input[type=submit]').prop('disabled', false).removeClass('disabled');
  };

  var toggleRecordDateAlert = function (message) {
    if (isModalForm) {
      return;
    }

    if (message) {
      $recordDateEmptyMessage.text(message);
      $recordDateEmptyAlert.removeClass('hidden');
      $recordDateHint.text(message).removeClass('hidden');
    } else {
      $recordDateEmptyAlert.addClass('hidden');
      $recordDateEmptyMessage.text('');
      $recordDateHint.text('').addClass('hidden');
    }

    syncSubmitButtonState();
  };

  var toggleOptionalHolidayMakeupBadge = function (isMakeup) {
    var $badge = $('#optional-holiday-makeup-badge');
    if (!$badge.length) {
      return;
    }

    if (isMakeup) {
      $badge.show();
    } else {
      $badge.hide();
    }
  };

  var applyDisciplinesToSelect = function (payload, options) {
    options = options || {};
    var disciplines = payload.disciplines || [];
    var selectedDisciplines = _.map(disciplines, function (discipline) {
      var label = discipline.description || discipline.name || discipline.text || '';
      return { id: discipline.id, text: label, name: label };
    });
    var previousDiscipline = getInputValue($discipline);

    if (isDisciplineReadonly && previousDiscipline) {
      var disciplineInList = _.find(selectedDisciplines, function (d) {
        return String(d.id) === String(previousDiscipline);
      });

      if (!disciplineInList) {
        var currentData = $discipline.select2('data');
        var currentLabel = currentData && (currentData.text || currentData.name);

        if (currentLabel) {
          selectedDisciplines.push({
            id: previousDiscipline,
            text: currentLabel,
            name: currentLabel
          });
        }
      }
    }

    $discipline.select2({ data: selectedDisciplines });

    if (previousDiscipline && _.find(selectedDisciplines, function (d) { return String(d.id) === String(previousDiscipline); })) {
      $discipline.select2('val', previousDiscipline);
    } else if (!isDisciplineReadonly && selectedDisciplines.length === 1) {
      $discipline.select2('val', selectedDisciplines[0].id);
    } else if (!isDisciplineReadonly) {
      $discipline.select2('val', '');
      runWithoutUnsavedTracking(function () {
        $discipline.trigger('change');
      });
    }

    toggleRecordDateAlert(payload.message);
    toggleOptionalHolidayMakeupBadge(payload.makeup);
    countLessons();
    if (window.ContentRecordEntryType) {
      window.ContentRecordEntryType.refresh();
    }

    if (options.reloadContents) {
      loadContents();
    } else {
      loadContentsIfNeeded();
    }
  };

  var disciplinesRequest = null;

  var reloadDisciplinesForSelectedDate = function (options) {
    options = options || {};
    var classroom_id = getInputValue($classroom);
    var date = getInputValue($recordDate);

    if (_.isEmpty(classroom_id) || _.isEmpty(date) || _.isEmpty(date.match(dateRegex))) {
      toggleRecordDateAlert(null);
      toggleOptionalHolidayMakeupBadge(false);
      return;
    }

    if (disciplinesRequest) {
      disciplinesRequest.abort();
    }

    disciplinesRequest = $.getJSON(apiPaths.disciplinesForRecordDate, {
      classroom_id: classroom_id,
      record_date: date
    }).done(function (payload) {
      if (getInputValue($recordDate) !== date) {
        return;
      }
      applyDisciplinesToSelect(payload || { disciplines: [], message: null }, options);
    }).fail(function (xhr) {
      if (xhr.statusText === 'abort' || getInputValue($recordDate) !== date) {
        return;
      }
      toggleRecordDateAlert('Não foi possível carregar as disciplinas para a data selecionada. Tente novamente.');
    });
  };


  var handleFetchContentsSuccess = function (data) {
    if (isPersistedRecord) {
      removeReloadedListItems('#contents-list');
    }

    // Adiciona os novos conteúdos retornados pelo servidor
    if (!_.isEmpty(data.contents)) {
      _.each(data.contents, function (content) {
        // Verifica se o conteúdo já existe (incluindo os manuais)
        // Se já existe, não adiciona novamente para evitar duplicatas
        var contentExists = $('#contents-list input[type=checkbox][data-content_description="' + content.description + '"]').length > 0;
        
        if (!contentExists) {
          var html = JST['templates/discipline_content_records/contents_list_item'](content);
          $('#contents-list').append(html);
        }
      });
      $('.list-group.checked-list-box .list-group-item:not(.initialized)').each(initializeListEvents);
    }
  }

  var handleFetchContentsError = function () {
    flashMessages.error('Ocorreu um erro ao buscar os conteúdos de acordo com filtros informados.');
  }

  var fetchContents = function (classroom_id, discipline_id, date) {
    var params = {
      classroom_id: classroom_id,
      discipline_id: discipline_id,
      date: date,
      student_id: getInputValue($student),
      fetch_for_discipline_records: true,
      format: "json"
    }
    $.ajax({
      url: Routes.contents_pt_br_path(params),
      success: handleFetchContentsSuccess,
      error: handleFetchContentsError
    });

  }

  var handleFetchObjectivesSuccess = function (data) {
    if (isPersistedRecord) {
      removeReloadedListItems('#objectives-list');
    }

    // Adiciona os novos objetivos retornados pelo servidor
    if (!_.isEmpty(data.objectives)) {
      _.each(data.objectives, function (objective) {
        // Verifica se o objetivo já existe (incluindo os manuais)
        // Se já existe, não adiciona novamente para evitar duplicatas
        var objectiveExists = $('#objectives-list input[type=checkbox][data-objective_description="' + objective.description + '"]').length > 0;
        
        if (!objectiveExists) {
          var html = JST['templates/discipline_content_records/objectives_list_item'](objective);
          $('#objectives-list').append(html);
        }
      });
      $('.list-group.checked-list-box .list-group-item:not(.initialized)').each(initializeListEvents);
    }
  }

  var fetchObjectives = function (classroom_id, discipline_id, date) {
    var params = {
      classroom_id: classroom_id,
      discipline_id: discipline_id,
      date: date,
      student_id: getInputValue($student),
      fetch_for_discipline_records: true,
      format: "json"
    }
    $.ajax({
      url: Routes.objectives_pt_br_path(params),
      success: handleFetchObjectivesSuccess,
      error: handleFetchContentsError
    });

  }

  var loadContents = function () {
    var classroom_id = getInputValue($classroom);
    var discipline_id = getInputValue($discipline);
    var date = getInputValue($recordDate);

    if (!_.isEmpty(classroom_id) &&
      !_.isEmpty(discipline_id) &&
      isValidRecordDate(date)) {

      clearContentsAndObjectivesLists();
      fetchContents(classroom_id, discipline_id, date);
      fetchObjectives(classroom_id, discipline_id, date);
    }
    // Se filtros inválidos: não limpar a lista (evita apagar HTML renderizado na edição).
  };

  // Só busca conteúdos via AJAX quando as listas ainda estão vazias (ex.: novo registro).
  // Na edição, o servidor já envia conteúdos/habilidades; chamar loadContents apagaria tudo.
  var loadContentsIfNeeded = function () {
    var hasContents = $('#contents-list .list-group-item').length > 0;
    var hasObjectives = $('#objectives-list .list-group-item').length > 0;
    if (hasContents || hasObjectives) {
      return;
    }
    loadContents();
  };

  $discipline.on('change', function () {
    var disciplineId = String(getInputValue($discipline) || '');
    if (disciplineId === lastDisciplineId) {
      countLessons();
      checkTeacherAbsenceForContent();
      return;
    }

    lastDisciplineId = disciplineId;
    loadContents();
    countLessons();
    checkTeacherAbsenceForContent();
  });

  var handleStudentSelectionChange = function () {
    var studentId = String(getStudentValue() || '');

    if (studentId === lastStudentId) {
      loadContents();
      return;
    }

    lastStudentId = studentId;
    loadExistingRecordForStudent(studentId);
  };

  $student.on('change', handleStudentSelectionChange);
  $student.on('select2:select select2:clear select2:unselect', function () {
    setTimeout(handleStudentSelectionChange, 0);
  });

  function checkTeacherAbsenceForContent() {
    var classroom_id = getInputValue($classroom);
    var discipline_id = getInputValue($discipline);
    var date = getInputValue($recordDate);
    var class_number = $class_number.val();

    if (_.isEmpty(classroom_id) || _.isEmpty(date) || !date.match(dateRegex)) {
      $('#teacher_absence_blocks_content_alert').hide();
      return;
    }

    $.ajax({
      url: Routes.check_teacher_absence_discipline_content_records_pt_br_path({
        record_date: date,
        classroom_id: classroom_id,
        discipline_id: discipline_id || '',
        class_number: class_number || '',
        format: 'json'
      }),
      success: function (data) {
        if (data && data.blocked) {
          if (data.message) {
            $('#teacher_absence_blocks_content_message').text(data.message);
          }
          $('#teacher_absence_blocks_content_alert').show();
        } else {
          $('#teacher_absence_blocks_content_alert').hide();
        }
      },
      error: function () {
        $('#teacher_absence_blocks_content_alert').hide();
      }
    });
  }

  $recordDate.on('change changeDate valid-date', function () {
    reloadDisciplinesForSelectedDate({ reloadContents: true });
    checkTeacherAbsenceForContent();
  });

  $class_number.on('change', function () {
    checkTeacherAbsenceForContent();
  });

  if (!isModalForm && getInputValue($classroom) && getInputValue($recordDate)) {
    reloadDisciplinesForSelectedDate();
  }

  // No modal (AEE/NEE) o helper da frequência sempre abre "novo"; precisa buscar o registro
  // já salvo na abertura — não só ao trocar o aluno.
  if (!isPersistedRecord && !_.isEmpty(apiPaths.findExisting) && (isModalForm || $student.length)) {
    loadExistingRecordForStudent(getStudentValue());
    if (isModalForm && getInputValue($discipline)) {
      countLessons();
    }
  } else if (!$("#contents-list li").length) {
    loadContentsIfNeeded();
  } else if (getInputValue($discipline)) {
    countLessons();
  }

  checkTeacherAbsenceForContent();

  function fetchDisciplines(classroom_id) {
    reloadDisciplinesForSelectedDate();
  }

  function setClassNumberValue(value) {
    var normalizedValue = value && parseInt(value, 10) > 0 ? String(value) : '';

    runWithoutUnsavedTracking(function () {
      try {
        if ($class_number.data('select2')) {
          $class_number.select2('val', normalizedValue);
        }
      } catch (e) {}

      $class_number.val(normalizedValue).trigger('change');
    });

    refreshBaselineIfUntouched();
  }

  function countLessons() {
    var classroom_id = getInputValue($classroom);
    var discipline_id = getInputValue($discipline);
    var date = getInputValue($recordDate);

    if (_.isEmpty(classroom_id) || _.isEmpty(discipline_id) || _.isEmpty(date) || !date.match(dateRegex)) {
      setClassNumberValue('');
      return;
    }

    $.ajax({
      url: Routes.count_lessons_lessons_boards_pt_br_path({
        classroom_id: classroom_id,
        discipline_id: discipline_id,
        date: date,
        format: 'json'
      }),
      success: handleCountLessonsSuccess,
      error: handleCountLessonsError
    });
  }

  function handleCountLessonsSuccess(data) {
    setClassNumberValue(data);
  }

  function handleCountLessonsError() {
    flashMessages.error('Ocorreu um erro ao contar aulas da disciplina na data selecionada.');
  }

  $('#discipline_content_record_content_record_attributes_contents_tags').on('change', function (e) {
    if (e.val.length) {
      var uniqueId = 'customId_' + idContentsCounter++;
      var content_description = e.val.join(", ");
      if (content_description.trim().length &&
        !$('input[type=checkbox][data-content_description="' + content_description + '"]').length) {

        var html = JST['templates/layouts/contents_list_manual_item']({
          id: uniqueId,
          description: content_description,
          model_name: 'discipline_content_record',
          submodel_name: 'content_record'
        });
        $('#contents-list').append(html);
        $('.list-group.checked-list-box .list-group-item:not(.initialized)').each(initializeListEvents);
        markContentFormChanged();
      } else {
        var content_input = $('input[type=checkbox][data-content_description="' + content_description + '"]');
        content_input.closest('li').show();
        content_input.prop('checked', true).trigger('change');
        markContentFormChanged();
      }

      $('.discipline_content_record_content_record_contents_tags .select2-input').val("");
    }
    $(this).val(null).trigger('change');
  });

  $('#discipline_content_record_content_record_attributes_objectives_tags').on('change', function (e) {
    if (e.val.length) {
      var uniqueId = 'customId_' + idContentsCounter++;
      var objective_description = e.val.join(", ");
      if (objective_description.trim().length &&
        !$('input[type=checkbox][data-objective_description="' + objective_description + '"]').length) {

        var html = JST['templates/layouts/objectives_list_manual_item']({
          id: uniqueId,
          description: objective_description,
          model_name: 'discipline_content_record',
          submodel_name: 'content_record'
        });

        $('#objectives-list').append(html);
        $('.list-group.checked-list-box .list-group-item:not(.initialized)').each(initializeListEvents);
        markContentFormChanged();
      } else {
        var objective_input = $('input[type=checkbox][data-objective_description="' + objective_description + '"]');
        objective_input.closest('li').show();
        objective_input.prop('checked', true).trigger('change');
        markContentFormChanged();
      }

      $('.discipline_content_record_content_record_objectives_tags .select2-input').val("");
    }
    $(this).val(null).trigger('change');
  });

  // Previne envio do form ao pressionar Enter no campo de tags (Select2)
  $(document).on('keypress', function(e) {
    const isEnter = (e.which === 13 || e.key === 'Enter');

    if (isEnter) {
      const $target = $(e.target);

      // Verifica se está no campo Select2 de contents_tags
      if ($target.closest('.discipline_content_record_content_record_contents_tags').length) {
        e.preventDefault();  // Cancela o submit do form

        // Encontra o <select> real do select2 e limpa
        // TODO: NÃO ESTÀ FUNCIONANDO, NÂO LIMPA OS CONTEUDOS NOVOS
        const $select = $target.closest('.discipline_content_record_content_record_contents_tags').find('select');
        $select.val(null).trigger('change');

        return false;        // Segurança extra
      }
    }
  });


});
